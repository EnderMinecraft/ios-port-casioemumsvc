#include "Config.hpp"
#include "CrashHandler/CrashHandler.hpp"
#include "Gui/PopUpDisplay.h"
#include "Gui/ThemeManager.h"
#include "Ui.hpp"
#include "imgui_impl_sdl2.h"

#include "Emulator.hpp"
#include "Localization.h"
#include "Logger.hpp"
#include "SDL_events.h"
#include "SDL_keyboard.h"
#include "SDL_mouse.h"
#include "SDL_video.h"
#include <SDL.h>
#include <SDL_image.h>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <iterator>
#include <map>
#include <mutex>
#include <ostream>
#include <sstream>
#include <string>
#include <thread>
#include <unordered_set>
#if _WIN32
#include <Windows.h>
#include <combaseapi.h>
#include <timeapi.h>
#pragma comment(lib, "winmm.lib")
#include "sdl_win32_extra.h"
#endif

#ifdef __ANDROID__
#include <unistd.h>
#endif
#ifdef ENABLE_SENTRY
#include <sentry.h>
#endif
#ifdef __APPLE__
#include <mach-o/dyld.h>
#include <unistd.h>
#endif
#ifdef CASIOEMU_IOS
#include "Ext/IosPlatform.h"
#endif
#include "StartupUi/StartupUi.h"
#include <Gui.h>
#include <Plugin/PluginMan.h>
#include <ThemeManager.h>
#include "DiscordRPC.h"

#include "TouchMouseTranslator.h"

using namespace casioemu;
SDL_Surface* background;
SDL_Texture* bg_txt;
bool low_perf_ext = false;

// Driver chain tried in order after a crash: default (auto) → opengl → software
static const char* kRendererDrivers[] = {"default", "opengl", "software"};
static const int kRendererDriverCount = 3;
static const char* kCrashLockFile = ".crash.switch_renderer";
static const char* kRendererHintFile = ".renderer_hint.cfg";

static std::string ReadRendererHint() {
	std::ifstream f(kRendererHintFile);
	if (!f.is_open())
		return "default";
	std::string s;
	std::getline(f, s);
	for (int i = 0; i < kRendererDriverCount; ++i)
		if (s == kRendererDrivers[i])
			return s;
	return "default";
}

static void WriteRendererHint(const std::string& driver) {
	std::ofstream f(kRendererHintFile, std::ios::trunc);
	if (f.is_open())
		f << driver;
}

static std::string NextRendererDriver(const std::string& current) {
	for (int i = 0; i < kRendererDriverCount - 1; ++i)
		if (current == kRendererDrivers[i])
			return kRendererDrivers[i + 1];
	return kRendererDrivers[kRendererDriverCount - 1];
}

static void TouchCrashLock() {
	std::ofstream f(kCrashLockFile, std::ios::trunc);
}

static void RemoveCrashLock() {
	std::filesystem::remove(kCrashLockFile);
}

static bool IsPointInImGuiWindow(float x, float y) {
	ImGuiContext* ctx = ImGui::GetCurrentContext();
	if (!ctx) {
		return false;
	}
	ImGuiContext& g = *ctx;
	ImVec2 p(x, y);

	ImGuiIO& io = ImGui::GetIO();

	if (io.WantCaptureMouse || ImGui::IsAnyItemActive()) {
		return true;
	}
	if ((top_bar_size > 0 && y < top_bar_size) || IsPointInOverlayPill(x, y))
		return true;

	for (int i = g.Windows.Size - 1; i >= 0; --i) {
		ImGuiWindow* window = g.Windows[i];

		if (!window) {
			continue;
		}

		if (!window->WasActive || window->Hidden) {
			continue;
		}

		const bool isDropdown = window->Name && strcmp(window->Name, "##cb_dropdown") == 0;
		if ((window->Flags & ImGuiWindowFlags_NoMouseInputs) || ((window->Flags & ImGuiWindowFlags_NoTitleBar) && !isDropdown)) {
			continue;
		}

		ImRect rect = window->OuterRectClipped;

		if (rect.Contains(p)) {
			return true;
		}
	}

	return false;
}

static bool IsPointInImGuiScrollableArea(float x, float y) {
	ImGuiContext* ctx = ImGui::GetCurrentContext();
	if (!ctx || ImGui::IsAnyItemActive()) {
		return false;
	}
	const ImVec2 p(x, y);
	for (int i = ctx->Windows.Size - 1; i >= 0; --i) {
		ImGuiWindow* win = ctx->Windows[i];
		if (!win || !win->WasActive || win->Hidden) {
			continue;
		}
		if (win->Flags & ImGuiWindowFlags_NoMouseInputs) {
			continue;
		}
		if (!win->OuterRectClipped.Contains(p)) {
			continue;
		}
		if (!(win->Flags & ImGuiWindowFlags_NoTitleBar) && y < win->Pos.y + win->TitleBarHeight) {
			return false;
		}
		if (win->ScrollbarY && x >= win->Pos.x + win->Size.x - ctx->Style.ScrollbarSize * 1.5f) {
			return false;
		}
		return win->ScrollMax.y > 0.0f;
	}
	return false;
}

static Uint32 GetEventWindowId(const SDL_Event& event) {
	switch (event.type) {
	case SDL_WINDOWEVENT:
		return event.window.windowID;
	case SDL_KEYDOWN:
	case SDL_KEYUP:
		return event.key.windowID;
	case SDL_TEXTEDITING:
	case SDL_TEXTINPUT:
		return event.text.windowID;
	case SDL_MOUSEMOTION:
		return event.motion.windowID;
	case SDL_MOUSEBUTTONDOWN:
	case SDL_MOUSEBUTTONUP:
		return event.button.windowID;
	case SDL_MOUSEWHEEL:
		return event.wheel.windowID;
	default:
		return 0;
	}
}

static void ProcessImGuiEvent(const SDL_Event& event) {
#ifdef __ANDROID__
	if (event.type == SDL_TEXTINPUT) {
		ThemeManager::Instance().RegisterInputGlyphs(event.text.text);
	}
#endif
	ImGui_ImplSDL2_ProcessEvent(&event);
}

static bool IsScreenMirrorWindowEvent(const SDL_Event& event) {
	const Uint32 windowId = GetEventWindowId(event);
	if (windowId == 0) {
		return false;
	}
	SDL_Window* eventWindow = SDL_GetWindowFromID(windowId);
	return eventWindow && SDL_GetWindowData(eventWindow, SCREEN_MIRROR_WINDOW_DATA_KEY);
}

#ifdef CASIOEMU_IOS
static std::atomic<bool> g_ios_in_background{false};

static int SDLCALL AppLifecycleEventWatch(void* userdata, SDL_Event* event) {
	auto* emu = static_cast<casioemu::Emulator*>(userdata);
	if (!emu || !event)
		return 1;
	if (event->type == SDL_APP_WILLENTERBACKGROUND) {
		g_ios_in_background.store(true, std::memory_order_relaxed);
		emu->FlushPersistentState();
		ThemeManager::Instance().SaveSettings();
	} else if (event->type == SDL_APP_DIDENTERFOREGROUND) {
		g_ios_in_background.store(false, std::memory_order_relaxed);
	} else if (event->type == SDL_APP_TERMINATING) {
		g_ios_in_background.store(true, std::memory_order_relaxed);
		emu->FlushPersistentState();
		ThemeManager::Instance().SaveSettings();
		emu->Shutdown();
	}
	return 1;
}
#endif

int main(int argc, char* argv[]) {
#ifdef _WIN32
	SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE);
	timeBeginPeriod(1);
	SetConsoleCP(65001); // Set to UTF8
	SetConsoleOutputCP(65001);
	CoInitializeEx(NULL, COINIT_APARTMENTTHREADED);
#endif //  _WIN32
#ifdef ENABLE_SENTRY
	sentry_options_t* options = sentry_options_new();
	sentry_options_set_dsn(options, "https://335230bc5e18c7b25464556638c4cfdc@o4510804732018688.ingest.us.sentry.io/4510805048950784");
	// This is also the default-path. For further information and recommendations:
	// https://docs.sentry.io/platforms/native/configuration/options/#database-path
	sentry_options_set_database_path(options, ".sentry");
	sentry_options_set_release(options, "CasioEmuMsvc@" EMULATOR_VERSION);
	sentry_options_set_debug(options, 1);
#ifdef _WIN32
	ConfigureSentryCrashHandler(options);
#endif
	sentry_init(options);
#endif
#ifdef __ANDROID__
	chdir(SDL_AndroidGetExternalStoragePath());
#elif defined(CASIOEMU_IOS)
	casioemu::ios::SyncBundleResources();
	casioemu::ios::InstallQuickActionHandler();
	chdir(casioemu::ios::GetDocumentsPath().c_str());
#elif defined(__APPLE__)
	char path[1024];
	uint32_t size = sizeof(path);
	if (_NSGetExecutablePath(path, &size) == 0) {
		char* last_slash = strrchr(path, '/');
		if (last_slash) {
			*last_slash = '\0';
			chdir(path);
		}
	}
#endif
	g_local.Load();
	ThemeManager::Instance().LoadSettings();

	DiscordRPC::Init();
  DiscordRPC::UpdatePresence("");

#ifndef CASIOEMU_MOBILE
	std::string rendererDriver = ReadRendererHint();
	bool previouslyCrashed = std::filesystem::exists(kCrashLockFile);
	if (previouslyCrashed) {
		rendererDriver = NextRendererDriver(rendererDriver);
		WriteRendererHint(rendererDriver);
		printf("[Startup][Warn] Previous session crashed. Switching renderer to: %s\n", rendererDriver.c_str());

		char msg[256];
		snprintf(msg, sizeof(msg),
			"The previous session crashed.\n"
			"Automatically switching to the '%s' renderer backend.\n"
			"If crashes persist, try updating your GPU drivers.\n"
			"If you think this is a error, delete .renderer_hint.cfg to reset to default.",
			rendererDriver.c_str());
		SDL_ShowSimpleMessageBox(SDL_MESSAGEBOX_WARNING, "CasioEmuMsvc - Renderer Fallback", msg, nullptr);

		RemoveCrashLock();
	}
	if (rendererDriver != "default") {
		// SDL_RENDER_DRIVER is checked by SDL when creating a renderer
		SDL_SetHint(SDL_HINT_RENDER_DRIVER, rendererDriver.c_str());
		printf("[Startup][Info] Renderer hint set to: %s\n", rendererDriver.c_str());
	}
#endif

	std::map<std::string, std::string> argv_map;
	for (int ix = 1; ix != argc; ++ix) {
		std::string key, value;
		char* eq_pos = strchr(argv[ix], '=');
		if (eq_pos) {
			key = std::string(argv[ix], eq_pos);
			value = eq_pos + 1;
		}
		else {
			key = "model";
			value = argv[ix];
		}

		if (argv_map.find(key) == argv_map.end())
			argv_map[key] = value;
		else
			logger::Info("[argv][Info] #%i: key '%s' already set\n", ix, key.c_str());
	}
	bool headless = argv_map.find("headless") != argv_map.end();
	std::shared_ptr<casioemu::ModelResourceStore> startup_resources;
	int sdlFlags = SDL_INIT_VIDEO | SDL_INIT_TIMER;
	if (SDL_Init(sdlFlags) != 0)
		PANIC("SDL_Init failed: %s\n", SDL_GetError());

	int imgFlags = IMG_INIT_PNG;
	if (IMG_Init(imgFlags) != imgFlags)
		PANIC("IMG_Init failed: %s\n", IMG_GetError());
	if (headless && argv_map["model"].empty()) {
		PANIC("No model path supplied.\n");
	}
	const bool launched_with_model = !argv_map["model"].empty();
	while (true) {
		if (argv_map["model"].empty()) {
			auto selection = sui_loop();
			argv_map["model"] = std::move(selection.model_path);
			startup_resources = std::move(selection.resources);
			if (argv_map["model"].empty()) {
				DiscordRPC::Shutdown();
				return 0;
			}
		}

	// After startupui has done its job:
	// startupui doesn't need that.
#ifdef CASIOEMU_MOBILE
	SDL_SetHint(SDL_HINT_TOUCH_MOUSE_EVENTS, "0");
	SDL_SetHint(SDL_HINT_MOUSE_TOUCH_EVENTS, "0");
#endif

	bool no_dbg = !argv_map["no_dbg"].empty();
	low_perf_ext = !argv_map["low_perf_ext"].empty();
#ifdef CASIOEMU_IOS
	g_ios_in_background.store(false, std::memory_order_relaxed);
#endif
	Emulator emulator(argv_map, false, std::move(startup_resources));
	m_emu = &emulator;
#ifdef CASIOEMU_IOS
	SDL_AddEventWatch(AppLifecycleEventWatch, &emulator);
#endif

	// static std::atomic<bool> running(true);
	
	DiscordRPC::UpdatePresence(emulator.ModelDefinition.model_name);

#ifdef CASIOEMU_MOBILE
	std::unordered_set<SDL_FingerID> calculatorFingers;
	TouchMouseTranslator touchTranslator(
		SDL_GetWindowID(emulator.window),

		[&](const SDL_Event& translatedEvent, TouchTarget target) {
			if (target == TouchTarget::ImGui) {
				ProcessImGuiEvent(translatedEvent);
				return;
			}

			emulator.UIEvent(translatedEvent);
		},

		[&](float x, float y) -> bool {
#ifdef SINGLE_WINDOW
			if (no_dbg) {
				return false;
			}
			return IsPointInImGuiWindow(x, y);
#else
			if (no_dbg || !guiCreated) {
				return false;
			}
			return IsPointInImGuiWindow(x, y);
#endif
		});
	touchTranslator.SetScrollHitTest([](float x, float y) -> bool {
		return IsPointInImGuiScrollableArea(x, y);
	});
#endif
	bool guiCreated = false;
	auto frame_event = SDL_RegisterEvents(1);
	std::atomic<bool> busy{false};
	std::atomic<bool> running{true};
	std::atomic<Uint64> ios_last_input_ms{SDL_GetTicks64()};
	std::thread t3([&]() {
		SDL_Event se{};
		se.type = frame_event;
		se.user.windowID = SDL_GetWindowID(emulator.window);
		while (running.load(std::memory_order_relaxed)) {
#ifdef CASIOEMU_IOS
			if (g_ios_in_background.load(std::memory_order_relaxed)) {
				SDL_Delay(200);
				continue;
			}
#endif
			if (!busy.load(std::memory_order_relaxed))
				SDL_PushEvent(&se);
#ifdef __ANDROID__
			SDL_Delay(40);
#elif defined(CASIOEMU_IOS)
			if (ThemeManager::Instance().Settings().lowPerformanceMode || low_perf_ext) {
				SDL_Delay(40);
			} else if ((SDL_GetTicks64() - ios_last_input_ms.load(std::memory_order_relaxed)) < 1500) {
				SDL_Delay(16);
			} else {
				SDL_Delay(40);
			}
#else
			if (ThemeManager::Instance().Settings().lowPerformanceMode || low_perf_ext)
				SDL_Delay(24);
			else
				SDL_Delay(1);
#endif
		}
	});
#ifdef _WIN32
	EnableDarkTitleBar(GetSDLWindowHandle(emulator.window));
#endif
	SDL_ShowWindow(emulator.window);
	SDL_RaiseWindow(emulator.window);
#ifdef DBG
	if (!no_dbg) {
		test_gui(&guiCreated, emulator.window, emulator.renderer);
		background = IMG_Load("background.jpg");
		bg_txt = 0;
		if (background) {
			bg_txt = SDL_CreateTextureFromSurface(renderer, background);
			ThemeManager::Instance().ExtractAndApplyAutoTint(bg_txt, renderer);
		}
	}
#endif

#if defined(_WIN32) || defined(__ANDROID__)
	LoadPlugins();
#endif
	while (emulator.Running()) {
		SDL_Event event{};
		busy.store(false, std::memory_order_relaxed);
		DiscordRPC::Update();
#ifdef CASIOEMU_IOS
		if (!SDL_WaitEventTimeout(&event, 50))
			continue;
		if (event.type != frame_event) {
			ios_last_input_ms.store(SDL_GetTicks64(), std::memory_order_relaxed);
		}
#else
		if (!SDL_PollEvent(&event))
			continue;
#endif
		busy.store(true, std::memory_order_relaxed);
		if (event.type == frame_event) {
#ifdef CASIOEMU_IOS
			if (g_ios_in_background.load(std::memory_order_relaxed)) {
				continue;
			}
#endif
			SDL_SetRenderDrawColor(renderer, 0, 0, 0, 255);
			SDL_RenderClear(renderer);
			if (bg_txt) {
				int w, h;
				SDL_GetRendererOutputSize(renderer, &w, &h);
				int bg_w, bg_h;
				SDL_QueryTexture(bg_txt, NULL, NULL, &bg_w, &bg_h);

				float window_aspect = (float)w / h;
				float bg_aspect = (float)bg_w / bg_h;

				SDL_Rect dst_rect;
				if (window_aspect > bg_aspect) {
					dst_rect.w = w;
					dst_rect.h = (int)(w / bg_aspect);
					dst_rect.x = 0;
					dst_rect.y = (h - dst_rect.h) / 2;
				}
				else {
					dst_rect.h = h;
					dst_rect.w = (int)(h * bg_aspect);
					dst_rect.x = (w - dst_rect.w) / 2;
					dst_rect.y = 0;
				}

				SDL_RenderCopy(renderer, bg_txt, NULL, &dst_rect);
			}
			SDL_SetRenderDrawColor(renderer, 0, 0, 0, 20);
			SDL_SetRenderDrawBlendMode(renderer, SDL_BLENDMODE_BLEND);
			SDL_RenderFillRect(renderer, 0);
#ifdef SINGLE_WINDOW
#ifdef CASIOEMU_IOS
			touchTranslator.Update(ImGui::GetIO().DeltaTime);
#endif
			emulator.Frame();
			{
				ImGuiIO& io = ImGui::GetIO();
				SDL_RenderSetScale(emulator.renderer, io.DisplayFramebufferScale.x, io.DisplayFramebufferScale.y);
			}
			gui_loop();

#ifdef CASIOEMU_MOBILE
			touchTranslator.RenderDebug(emulator.renderer);
#endif

			SDL_RenderSetScale(emulator.renderer, 1.0f, 1.0f);
			SDL_RenderPresent(emulator.renderer);
#else
			if (!no_dbg) {
				gui_loop();
			}
			emulator.Frame();
			SDL_RenderPresent(emulator.renderer);
#endif
			if (!no_dbg) {
				ThemeManager::Instance().ProcessFontRebuild();
				if (ThemeManager::Instance().IsBgReloadRequested()) {
					SDL_DestroyTexture(bg_txt);
					SDL_FreeSurface(background);
					background = IMG_Load("background.jpg");
					if (background) {
						bg_txt = SDL_CreateTextureFromSurface(renderer, background);
						ThemeManager::Instance().ExtractAndApplyAutoTint(bg_txt, renderer);
					}
					ThemeManager::Instance().ClearBgReloadRequest();
				}
			}
			while (SDL_PollEvent(&event)) {
				if (event.type != frame_event)
					goto hld;
			}
			continue;
		}

	hld:
		int wid, hei;
		SDL_GetWindowSize(window ? window : emulator.window, &wid, &hei);
		const Uint32 eventWindowId = GetEventWindowId(event);
		if (IsScreenMirrorWindowEvent(event)) {
			if (event.type == SDL_KEYDOWN || event.type == SDL_KEYUP) {
				event.key.windowID = SDL_GetWindowID(emulator.window);
				emulator.UIEvent(event);
			}
			continue;
		}
		switch (event.type) {
#ifdef CASIOEMU_IOS
		case SDL_DROPFILE:
			if (event.drop.file) {
				casioemu::ios::SetPendingOpenInFile(event.drop.file);
				SDL_free(event.drop.file);
			}
			break;
#endif
		case SDL_WINDOWEVENT:
			switch (event.window.event) {
			case SDL_WINDOWEVENT_CLOSE:
				// The mirror event watcher can destroy its window before this queued
				// close event reaches the main loop. In that case SDL_GetWindowFromID
				// can no longer identify it, so only close the application for one of
				// the two actual application windows.
				if ((!emulator.window || eventWindowId != SDL_GetWindowID(emulator.window)) &&
					(!window || eventWindowId != SDL_GetWindowID(window))) {
					break;
				}
				emulator.Shutdown();
				std::exit(0);
				break;
			case SDL_WINDOWEVENT_RESIZED:
				break;
			}
			break;
#ifdef CASIOEMU_MOBILE
		case SDL_FINGERDOWN: {
			const float fx = event.tfinger.x * static_cast<float>(wid);
			const float fy = event.tfinger.y * static_cast<float>(hei);
			const bool inEmu = (fx >= emulator.emu_rect.x && fx < emulator.emu_rect.x + emulator.emu_rect.w &&
			                    fy >= emulator.emu_rect.y && fy < emulator.emu_rect.y + emulator.emu_rect.h);
			if (!IsPointInImGuiWindow(fx, fy) && inEmu) {
				calculatorFingers.insert(event.tfinger.fingerId);
				emulator.UIEvent(event);
			} else {
				touchTranslator.HandleEvent(event, wid, hei);
			}
			break;
		}
		case SDL_FINGERUP:
			if (calculatorFingers.erase(event.tfinger.fingerId) > 0) {
				emulator.UIEvent(event);
			} else {
				touchTranslator.HandleEvent(event, wid, hei);
			}
			break;
		case SDL_FINGERMOTION:
			if (calculatorFingers.count(event.tfinger.fingerId) == 0) {
				touchTranslator.HandleEvent(event, wid, hei);
			}
			break;
#ifdef CASIOEMU_IOS
		case SDL_MOUSEBUTTONDOWN:
		case SDL_MOUSEBUTTONUP:
			if (event.button.which == SDL_TOUCH_MOUSEID)
				break;
			[[fallthrough]];
		case SDL_MOUSEMOTION:
			if (event.type == SDL_MOUSEMOTION && event.motion.which == SDL_TOUCH_MOUSEID)
				break;
			goto ipad_mouse_fallthrough;
#endif
#else
		case SDL_MOUSEBUTTONDOWN:
		case SDL_MOUSEBUTTONUP:
		case SDL_MOUSEMOTION:
#endif
		case SDL_KEYDOWN:
#ifdef CASIOEMU_IOS
			if (event.key.keysym.mod & KMOD_GUI) {
				bool handledCmd = true;
				switch (event.key.keysym.sym) {
				case SDLK_r:
					emulator.RequestReset();
					break;
				case SDLK_p:
					emulator.SetPaused(!emulator.GetPaused());
					casioemu::ios::RefreshIpadQuickPill();
					break;
				case SDLK_s:
					emulator.screenshot_requested.store(true);
					break;
				case SDLK_o:
					emulator.RequestReturnToMenu();
					emulator.Shutdown();
					break;
				case SDLK_l:
					if (casioemu::ios::IsIpad()) {
						casioemu::ios::SetIpadCalcDockMode((casioemu::ios::GetIpadCalcDockMode() + 1) % 3);
						casioemu::ios::RefreshIpadQuickPill();
					}
					break;
				case SDLK_d:
					if (!no_dbg && !windows.empty() && windows[0]) {
						windows[0]->open = !windows[0]->open;
						if (windows[0]->open) windows[0]->BringToFront();
					}
					break;
				case SDLK_1:
					emulator.speed_mode.store(0, std::memory_order_relaxed);
					casioemu::ios::RefreshIpadQuickPill();
					break;
				case SDLK_2:
					emulator.speed_mode.store(1, std::memory_order_relaxed);
					casioemu::ios::RefreshIpadQuickPill();
					break;
				case SDLK_3:
					emulator.speed_mode.store(2, std::memory_order_relaxed);
					casioemu::ios::RefreshIpadQuickPill();
					break;
				default:
					handledCmd = false;
					break;
				}
				if (handledCmd) break;
			}
#endif
		case SDL_KEYUP:
		case SDL_TEXTINPUT:
		case SDL_MOUSEWHEEL:
#ifdef CASIOEMU_IOS
		ipad_mouse_fallthrough:
#endif
#ifdef SINGLE_WINDOW
			ProcessImGuiEvent(event);
			if (ImGui::GetIO().WantCaptureMouse) {
				break;
			}
#else
			if (!no_dbg)
				if (guiCreated && eventWindowId != 0 && window && eventWindowId == SDL_GetWindowID(window)) {
					ProcessImGuiEvent(event);
					break;
				}
#endif
			[[fallthrough]];
		default:
			emulator.UIEvent(event);
			break;
		}
	}
	running = false;
	if (t3.joinable()) {
		t3.join();
	}
	if (bg_txt) {
		SDL_DestroyTexture(bg_txt);
		bg_txt = nullptr;
	}
	if (background) {
		SDL_FreeSurface(background);
		background = nullptr;
	}
#ifdef CASIOEMU_IOS
	SDL_DelEventWatch(AppLifecycleEventWatch, &emulator);
#endif
	emulator.StopExecution();
	const bool return_to_menu = emulator.ReturnToMenuRequested() && !launched_with_model;
#ifdef CASIOEMU_IOS
	if (return_to_menu) {
		casioemu::ios::ConsumeQuickActionModelPath();
	}
#endif
	if (!no_dbg && guiCreated) {
		gui_cleanup_session();
	}
	if (!return_to_menu) {
		break;
	}
	argv_map["model"].clear();
	startup_resources.reset();
	}
#ifdef ENABLE_SENTRY
	sentry_close();
#endif
	DiscordRPC::Shutdown();
	IMG_Quit();
	SDL_Quit();
	return 0;
};
