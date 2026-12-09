#include "Emulator.hpp"
#include "Chipset/T4xCore.hpp"
#include "Chipset/Chipset.hpp"
#include "Logger.hpp"
#include "ModelConfig.h"
#include "Gui/ThemeManager.h"
#include "json.hpp"
#include "ModelInfo.h"
#include "RendererBackend.h"
#include "Gui/Ui.hpp"
#ifdef CASIOEMU_IOS
#include "Ext/IosPlatform.h"
#endif
#include <SDL.h>
#include <cassert>
#include <chrono>
#include <cmath>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <iterator>
#include <limits>
#include <sstream>
#include <string>
#include <utility>

namespace casioemu {
	namespace {
		unsigned int GetLimitedCyclesPerSecond(int hardware_id) {
			switch (hardware_id) {
			// case HW_FX_5800P:
			case HW_ES_PLUS:
				return 128 * 1024 * 2;
			case HW_SOLARII:
				return 64 * 1024 * 2;
			case HW_CLASSWIZ:
				return 1024 * 1024 * 2;
			default:
				return 2048 * 1024 * 2;
			}
		}

		unsigned int GetEpsCyclesPerSecond(const ModelInfo& model) {
			constexpr unsigned int default_cycles_per_second = 100000;
			const auto iter = model.extra.find("cycles_per_second");
			if (iter == model.extra.end())
				return default_cycles_per_second;

			try {
				std::size_t pos = 0;
				const auto value = std::stoull(iter->second, &pos, 0);
				if (pos != iter->second.size() || value == 0 ||
					value > std::numeric_limits<unsigned int>::max())
					PANIC("Invalid EPS6800 cycles_per_second value: %s\n", iter->second.c_str());
				return static_cast<unsigned int>(value);
			}
			catch (const std::exception&) {
				PANIC("Invalid EPS6800 cycles_per_second value: %s\n", iter->second.c_str());
			}
			return default_cycles_per_second;
		}

		unsigned int GetEpsTimer1SourceHz(const ModelInfo& model) {
			const auto iter = model.extra.find("timer1_source_hz");
			if (iter == model.extra.end())
				return 0;

			try {
				std::size_t pos = 0;
				const auto value = std::stoull(iter->second, &pos, 0);
				if (pos != iter->second.size() || value == 0 ||
					value > std::numeric_limits<unsigned int>::max())
					PANIC("Invalid EPS6800 timer1_source_hz value: %s\n", iter->second.c_str());
				return static_cast<unsigned int>(value);
			}
			catch (const std::exception&) {
				PANIC("Invalid EPS6800 timer1_source_hz value: %s\n", iter->second.c_str());
			}
			return 0;
		}

		bool ShouldLimitSpeed(const ModelInfo& model) {
			return model.hardware_id == HW_TI_MULTI_VIEW || IsEpsFamily(model.hardware_id) || model.real_hardware ||
				model.extra.find("limit_spd") != model.extra.end();
		}

		unsigned int GetTimerInterval(int hardware_id) {
			const auto* descriptor = FindHardwareDescriptor(static_cast<unsigned short>(hardware_id));
			unsigned int interval = descriptor ? descriptor->timer_interval_ms : 20;
#ifdef CASIOEMU_IOS
			interval = std::min(interval, 10u);
#endif
			return interval;
		}

		bool HasSvgExtension(const std::string& path) {
			const auto ext = std::filesystem::path(path).extension().string();
			if (ext.size() != 4)
				return false;
			return (ext[0] == '.') &&
				(ext[1] == 's' || ext[1] == 'S') &&
				(ext[2] == 'v' || ext[2] == 'V') &&
				(ext[3] == 'g' || ext[3] == 'G');
		}

		std::string ReadBinaryFile(const std::string& path) {
			std::ifstream stream(path, std::ios::binary);
			if (!stream)
				return {};
			return {std::istreambuf_iterator<char>{stream}, std::istreambuf_iterator<char>{}};
		}

		SDL_Texture* CreateSizedSvgTexture(SDL_Renderer* renderer, const std::string& svg, int width, int height) {
			if (!renderer || svg.empty() || width <= 0 || height <= 0)
				return nullptr;
			SDL_RWops* rw = SDL_RWFromConstMem(svg.data(), static_cast<int>(svg.size()));
			if (!rw)
				return nullptr;
			SDL_Surface* surface = IMG_LoadSizedSVG_RW(rw, width, height);
			SDL_RWclose(rw);
			if (!surface) {
				SDL_Log("[Emulator][Warn] IMG_LoadSizedSVG_RW failed for interface SVG: %s", IMG_GetError());
				return nullptr;
			}
			SDL_Texture* texture = SDL_CreateTextureFromSurface(renderer, surface);
			SDL_FreeSurface(surface);
			if (texture)
				SDL_SetTextureBlendMode(texture, SDL_BLENDMODE_BLEND);
			return texture;
		}

		SDL_Renderer* TryCreateRendererWithTargetTexture(SDL_Window* window, const std::string& driver_label, std::string& errors) {
			struct RendererAttempt {
				Uint32 flags;
				const char* label;
			};
			const RendererAttempt attempts[] = {
				{SDL_RENDERER_ACCELERATED | SDL_RENDERER_TARGETTEXTURE, "accelerated target texture"},
				{SDL_RENDERER_TARGETTEXTURE, "target texture"},
				{0, "default"}
			};

			for (const auto& attempt : attempts) {
				SDL_ClearError();
				SDL_Renderer* result = SDL_CreateRenderer(window, -1, attempt.flags);
				if (!result) {
					errors += driver_label;
					errors += ", ";
					errors += attempt.label;
					errors += ": ";
					errors += SDL_GetError();
					errors += "\n";
					continue;
				}

				SDL_RendererInfo info{};
				if (SDL_GetRendererInfo(result, &info) == 0 && (info.flags & SDL_RENDERER_TARGETTEXTURE)) {
					SDL_Log("[Emulator][Info] Using SDL renderer '%s' (%s, %s, flags=0x%x)",
						info.name ? info.name : "unknown",
						driver_label.c_str(),
						attempt.label,
						info.flags);
					return result;
				}

				errors += driver_label;
				errors += ", ";
				errors += attempt.label;
				errors += ": renderer does not support target textures\n";
				SDL_DestroyRenderer(result);
			}

			return nullptr;
		}

		SDL_Renderer* CreateRendererWithTargetTexture(SDL_Window* window) {
			const char* initial_hint_value = SDL_GetHint(SDL_HINT_RENDER_DRIVER);
			const std::string initial_hint = initial_hint_value ? initial_hint_value : "";
			const std::string initial_label = initial_hint.empty() ? "current renderer hint" : "renderer hint '" + initial_hint + "'";
			std::string errors;

			SDL_Renderer* result = TryCreateRendererWithTargetTexture(window, initial_label, errors);
			if (result)
				return result;

			if (!initial_hint.empty()) {
				SDL_SetHint(SDL_HINT_RENDER_DRIVER, nullptr);
				result = TryCreateRendererWithTargetTexture(window, "SDL default renderer selection", errors);
				if (result)
					return result;
			}

			if (initial_hint != "software") {
				SDL_SetHint(SDL_HINT_RENDER_DRIVER, "software");
				result = TryCreateRendererWithTargetTexture(window, "software renderer hint", errors);
				if (result)
					return result;
			}

			if (initial_hint.empty())
				SDL_SetHint(SDL_HINT_RENDER_DRIVER, nullptr);
			else
				SDL_SetHint(SDL_HINT_RENDER_DRIVER, initial_hint.c_str());
			SDL_SetError("No SDL renderer with target texture support is available.\n%s", errors.c_str());
			return nullptr;
		}
	}

	Emulator::Emulator(std::map<std::string, std::string>& _argv_map, bool _paused, std::shared_ptr<ModelResourceStore> resources)
		: Paused(_paused), model_resources(std::move(resources)), argv_map(_argv_map), chipset(*new Chipset(*this)), m_step_requested(false) {
		// std::lock_guard<decltype(access_mx)> access_lock(access_mx);

		running = true;
		model_path = argv_map["model"];

		LoadModelDefition();

		int hardware_id = ModelDefinition.hardware_id;
		if (hardware_id < HW_MIN || hardware_id > HW_MAX)
			PANIC("Unknown hardware id %d\n", hardware_id);
		this->hardware_id = (HardwareId)hardware_id;
		const bool full_spd = !ShouldLimitSpeed(ModelDefinition) && !ThemeManager::Instance().Settings().limitEmuSpeed;
		if (!full_spd) {
			cycles_per_second = GetLimitedCyclesPerSecond(hardware_id);
		}
		else {
			cycles_per_second = 1024 * 1024 * 8;
		}
		if (IsEpsFamily(hardware_id)) {
			cycles_per_second = GetEpsCyclesPerSecond(ModelDefinition);
			eps_timer1_source_hz = GetEpsTimer1SourceHz(ModelDefinition);
		}
		if (hardware_id == HW_TI_MULTI_VIEW) cycles_per_second = 1000000; // Microsecond scheduling, as in the reference JS.
		timer_interval = GetTimerInterval(hardware_id);

		{
			std::string clockOverrideStr;
			try {
				std::ifstream cifs("model_clock_overrides.json");
				if (cifs) {
					nlohmann::json cj = nlohmann::json::parse(cifs);
					const std::string folderKey = std::filesystem::path(model_path).filename().string();
					if (cj.is_object() && cj.contains(folderKey) && cj[folderKey].is_string()) {
						clockOverrideStr = cj[folderKey].get<std::string>();
					}
				}
			} catch (...) {}
			if (clockOverrideStr.empty()) {
				if (auto it = ModelDefinition.extra.find("clock_override_hz"); it != ModelDefinition.extra.end()) {
					clockOverrideStr = it->second;
				}
			}
			if (!clockOverrideStr.empty()) {
				try {
					unsigned long long ov = std::stoull(clockOverrideStr);
					if (ov > 0) cycles_per_second = static_cast<unsigned int>(ov);
				} catch (...) {}
			}
		}
		cycles.Setup(cycles_per_second, timer_interval);
		chipset.Setup();

		BatteryVoltage = 1.5;
		SolarPanelVoltage = 1.5;

		interface_background = ModelDefinition.sprites["rsd_interface"];
		if (interface_background.dest.x != 0 || interface_background.dest.y != 0)
			PANIC("rsd_interface must have dest x and y coordinate zero\n");

		auto width = interface_background.dest.w;
		auto height = interface_background.dest.h;
		try {
			std::size_t pos;

			auto width_iter = argv_map.find("width");
			if (width_iter != argv_map.end()) {
				width = std::stoi(width_iter->second, &pos, 0);
				if (pos != width_iter->second.size())
					PANIC("width parameter has extraneous trailing characters\n");
			}

			auto height_iter = argv_map.find("height");
			if (height_iter != argv_map.end()) {
				height = std::stoi(height_iter->second, &pos, 0);
				if (pos != height_iter->second.size())
					PANIC("height parameter has extraneous trailing characters\n");
			}
		}
		catch (std::invalid_argument const&) {
			PANIC("invalid width/height parameter\n");
		}
		catch (std::out_of_range const&) {
			PANIC("out of range width/height parameter\n");
		}
		SDL_SetHint(SDL_HINT_RENDER_SCALE_QUALITY, "best");
		window = SDL_CreateWindow(
			std::string(ModelDefinition.model_name).c_str(),
			SDL_WINDOWPOS_UNDEFINED,
			SDL_WINDOWPOS_UNDEFINED,
			width, height,
#ifdef CASIOEMU_IOS
			SDL_WINDOW_HIDDEN | SDL_WINDOW_RESIZABLE | SDL_WINDOW_ALLOW_HIGHDPI);
#else
			SDL_WINDOW_HIDDEN | SDL_WINDOW_RESIZABLE);
#endif
		if (!window)
			PANIC("SDL_CreateWindow failed: %s\n", SDL_GetError());
		SetPreferredRendererDriverHint();
		renderer = CreateRendererWithTargetTexture(window);
		if (!renderer)
			PANIC("SDL_CreateRenderer failed: %s\n", SDL_GetError());

		interface_is_svg = HasSvgExtension(ModelDefinition.interface_path);
		if (model_resources) {
			const auto interface_data = ReadModelResource(ModelDefinition.interface_path);
			if (interface_is_svg) interface_svg_data.assign(interface_data.begin(), interface_data.end());
			SDL_RWops* rw = SDL_RWFromConstMem(interface_data.data(), static_cast<int>(interface_data.size()));
			interface_surface = rw ? IMG_Load_RW(rw, 1) : nullptr;
		}
		else {
			const auto interface_path = GetModelFilePath(ModelDefinition.interface_path);
			if (interface_is_svg) interface_svg_data = ReadBinaryFile(interface_path);
			interface_surface = IMG_Load(interface_path.c_str());
		}
		if (!interface_surface)
			PANIC("IMG_Load failed: %s\n", IMG_GetError());
		interface_texture = SDL_CreateTextureFromSurface(renderer, interface_surface);

		SetupInternals();
		cycles.Reset();
		// EPS reset clears CPU/SFR state but preserves its RAM image. Do this before
		// the worker starts so firmware sees a clean reset with the restored RAM.
		if (IsEpsFamily(hardware_id) || hardware_id == HW_TI_MULTI_VIEW)
			chipset.Reset();
		if ((IsEpsFamily(hardware_id) || hardware_id == HW_TI_MULTI_VIEW) && argv_map.find("paused") != argv_map.end())
			SetPaused(true);
		#ifdef __EMSCRIPTEN__
		tick_thread = nullptr;
		#else
		const bool limit_spd = ShouldLimitSpeed(ModelDefinition) || ThemeManager::Instance().Settings().limitEmuSpeed;
		if (limit_spd) {
			tick_thread = new std::thread([this] {
				auto iteration_end = std::chrono::steady_clock::now();
				while (1) {
					{
						// std::lock_guard<decltype(access_mx)> access_lock(access_mx);
						if (!Running())
							break;
						TimerCallback();
					}

					iteration_end += std::chrono::milliseconds(timer_interval);
					auto now = std::chrono::steady_clock::now();
					if (iteration_end > now)
						std::this_thread::sleep_until(iteration_end);
					else // in case the computer is not fast enough or Paused
						iteration_end = now;
				}
				});
		}
		else {
			tick_thread = new std::thread([this] {
				while (1) {
					bool is_paused = false;
					{
						const std::lock_guard execution_lock(access_mx);
						if (!Running())
							break;
						if (reset_requested.exchange(false, std::memory_order_relaxed))
							chipset.Reset();
						is_paused = Paused.load(std::memory_order_relaxed);
						if (!is_paused) {
							for (int batch = 0; batch < 256 && Running() && !Paused.load(std::memory_order_relaxed); ++batch) {
								if (reset_requested.exchange(false, std::memory_order_relaxed))
									chipset.Reset();
								Tick();
							}
						}
					}
					if (is_paused)
						std::this_thread::sleep_for(std::chrono::milliseconds(5));
					else
						std::this_thread::yield();
				}
				});
			emu_tick_timer_id = SDL_AddTimer(
				25,
				[](Uint32 interval, void* param) -> Uint32 {
					auto emu = ((Emulator*)param);
					emu->chipset.EmulatorTick();
					return interval;
				},
				this);
		}
		if (!ModelDefinition.real_hardware && limit_spd) {
			emu_tick_timer_id = SDL_AddTimer(
				25,
				[](Uint32 interval, void* param) -> Uint32 {
					auto emu = ((Emulator*)param);
					emu->chipset.EmulatorTick();
					return interval;
				},
				this);
		}
		#endif

		RunStartupScript();

		if (!IsEpsFamily(hardware_id) && hardware_id != HW_TI_MULTI_VIEW)
			chipset.Reset();

		if (argv_map.find("paused") != argv_map.end())
			SetPaused(true);

		pause_on_mem_error = argv_map.find("pause_on_mem_error") != argv_map.end();
	}

	Emulator::Emulator(ModelInfo def, bool paused, bool headless, std::string modelPath) : Paused(paused), argv_map(*new std::map<std::string, std::string>()), chipset(*new Chipset(*this)), m_step_requested(false), headless(headless) {
		running = true;
		model_path = modelPath.empty() ? argv_map["model"] : std::move(modelPath);

		ModelDefinition = def;

		int hardware_id = ModelDefinition.hardware_id;
		if (hardware_id < HW_MIN || hardware_id > HW_MAX)
			PANIC("Unknown hardware id %d\n", hardware_id);
		this->hardware_id = (HardwareId)hardware_id;
		const bool full_spd = !ShouldLimitSpeed(ModelDefinition) && !ThemeManager::Instance().Settings().limitEmuSpeed;
		if (!full_spd) {
			cycles_per_second = GetLimitedCyclesPerSecond(hardware_id);
		}
		else {
			cycles_per_second = 1024 * 1024 * 8;
		}
		if (IsEpsFamily(hardware_id)) {
			cycles_per_second = GetEpsCyclesPerSecond(ModelDefinition);
			eps_timer1_source_hz = GetEpsTimer1SourceHz(ModelDefinition);
		}
		if (hardware_id == HW_TI_MULTI_VIEW) cycles_per_second = 1000000; // Microsecond scheduling, as in the reference JS.
		timer_interval = GetTimerInterval(hardware_id);

		{
			std::string clockOverrideStr;
			try {
				std::ifstream cifs("model_clock_overrides.json");
				if (cifs) {
					nlohmann::json cj = nlohmann::json::parse(cifs);
					const std::string folderKey = std::filesystem::path(model_path).filename().string();
					if (cj.is_object() && cj.contains(folderKey) && cj[folderKey].is_string()) {
						clockOverrideStr = cj[folderKey].get<std::string>();
					}
				}
			} catch (...) {}
			if (clockOverrideStr.empty()) {
				if (auto it = ModelDefinition.extra.find("clock_override_hz"); it != ModelDefinition.extra.end()) {
					clockOverrideStr = it->second;
				}
			}
			if (!clockOverrideStr.empty()) {
				try {
					unsigned long long ov = std::stoull(clockOverrideStr);
					if (ov > 0) cycles_per_second = static_cast<unsigned int>(ov);
				} catch (...) {}
			}
		}
		cycles.Setup(cycles_per_second, timer_interval);
		chipset.Setup();

		BatteryVoltage = 1.5;
		SolarPanelVoltage = 1.5;
		if (!headless) {
			interface_background = ModelDefinition.sprites["rsd_interface"];
			if (interface_background.dest.x != 0 || interface_background.dest.y != 0)
				PANIC("rsd_interface must have dest x and y coordinate zero\n");

			auto width = interface_background.dest.w;
			auto height = interface_background.dest.h;
			try {
				std::size_t pos;

				auto width_iter = argv_map.find("width");
				if (width_iter != argv_map.end()) {
					width = std::stoi(width_iter->second, &pos, 0);
					if (pos != width_iter->second.size())
						PANIC("width parameter has extraneous trailing characters\n");
				}

				auto height_iter = argv_map.find("height");
				if (height_iter != argv_map.end()) {
					height = std::stoi(height_iter->second, &pos, 0);
					if (pos != height_iter->second.size())
						PANIC("height parameter has extraneous trailing characters\n");
				}
			}
			catch (std::invalid_argument const&) {
				PANIC("invalid width/height parameter\n");
			}
			catch (std::out_of_range const&) {
				PANIC("out of range width/height parameter\n");
			}
			SDL_SetHint(SDL_HINT_RENDER_SCALE_QUALITY, "best");
			window = SDL_CreateWindow(
				std::string(ModelDefinition.model_name).c_str(),
				SDL_WINDOWPOS_UNDEFINED,
				SDL_WINDOWPOS_UNDEFINED,
				width, height,
#ifdef CASIOEMU_IOS
				SDL_WINDOW_HIDDEN | SDL_WINDOW_RESIZABLE | SDL_WINDOW_ALLOW_HIGHDPI);
#else
				SDL_WINDOW_HIDDEN | SDL_WINDOW_RESIZABLE);
#endif
			if (!window)
				PANIC("SDL_CreateWindow failed: %s\n", SDL_GetError());
			SetPreferredRendererDriverHint();
			renderer = CreateRendererWithTargetTexture(window);
			if (!renderer)
				PANIC("SDL_CreateRenderer failed: %s\n", SDL_GetError());

			interface_is_svg = HasSvgExtension(ModelDefinition.interface_path);
			const auto interface_path = GetModelFilePath(ModelDefinition.interface_path);
			if (interface_is_svg) interface_svg_data = ReadBinaryFile(interface_path);
			interface_surface = IMG_Load(interface_path.c_str());
			if (!interface_surface)
				PANIC("IMG_Load failed: %s\n", IMG_GetError());
			interface_texture = SDL_CreateTextureFromSurface(renderer, interface_surface);
		}
		SetupInternals();
		cycles.Reset();
		// EPS reset clears CPU/SFR state but preserves its RAM image. Do this before
		// the worker starts so firmware sees a clean reset with the restored RAM.
		if (IsEpsFamily(hardware_id) || hardware_id == HW_TI_MULTI_VIEW)
			chipset.Reset();
		if (!headless) {
		#ifdef __EMSCRIPTEN__
			tick_thread = nullptr;
		#else
			const bool limit_spd = ShouldLimitSpeed(ModelDefinition) || ThemeManager::Instance().Settings().limitEmuSpeed;
			if (limit_spd) {
				tick_thread = new std::thread([this] {
					auto iteration_end = std::chrono::steady_clock::now();
					while (1) {
						{
							// std::lock_guard<decltype(access_mx)> access_lock(access_mx);
							if (!Running())
								break;
							TimerCallback();
						}

						iteration_end += std::chrono::milliseconds(timer_interval);
						auto now = std::chrono::steady_clock::now();
						if (iteration_end > now)
							std::this_thread::sleep_until(iteration_end);
						else // in case the computer is not fast enough or Paused
							iteration_end = now;
					}
					});
			}
			else {
				tick_thread = new std::thread([this] {
					while (1) {
						bool is_paused = false;
						{
							const std::lock_guard execution_lock(access_mx);
							if (!Running())
								break;
							if (reset_requested.exchange(false, std::memory_order_relaxed))
								chipset.Reset();
							is_paused = Paused.load(std::memory_order_relaxed);
							if (!is_paused) {
								for (int batch = 0; batch < 256 && Running() && !Paused.load(std::memory_order_relaxed); ++batch) {
									if (reset_requested.exchange(false, std::memory_order_relaxed))
										chipset.Reset();
									Tick();
								}
							}
						}
						if (is_paused)
							std::this_thread::sleep_for(std::chrono::milliseconds(5));
						else
							std::this_thread::yield();
					}
					});
				emu_tick_timer_id = SDL_AddTimer(
					25,
					[](Uint32 interval, void* param) -> Uint32 {
						auto emu = ((Emulator*)param);
						emu->chipset.EmulatorTick();
						return interval;
					},
					this);
			}
			if (!ModelDefinition.real_hardware && limit_spd) {
				emu_tick_timer_id = SDL_AddTimer(
					25,
					[](Uint32 interval, void* param) -> Uint32 {
						auto emu = ((Emulator*)param);
						emu->chipset.EmulatorTick();
						return interval;
					},
					this);
			}
		#endif

			RunStartupScript();
		}

		if (!IsEpsFamily(hardware_id) && hardware_id != HW_TI_MULTI_VIEW)
			chipset.Reset();
	}

	Emulator::~Emulator() {
		if (!headless) {
			if (emu_tick_timer_id) {
				SDL_RemoveTimer(emu_tick_timer_id);
				emu_tick_timer_id = 0;
			}
			if (tick_thread && tick_thread->joinable())
				tick_thread->join();
			delete tick_thread;

			// std::lock_guard<decltype(access_mx)> access_lock(access_mx);
			// Peripherals own SDL resources (including screen capture and mirror
			// resources), so destroy them before the renderer they use.
			delete& chipset;

			if (scaled_interface_texture)
				SDL_DestroyTexture(scaled_interface_texture);
			if (cached_frame_texture)
				SDL_DestroyTexture(cached_frame_texture);
			SDL_DestroyTexture(interface_texture);
			if (interface_surface)
				SDL_FreeSurface(interface_surface);
			SDL_DestroyRenderer(renderer);
			SDL_DestroyWindow(window);
		}

		else {
			delete& chipset;
		}
	}

	void Emulator::HandleMemoryError() {
		if (pause_on_mem_error) {
			logger::Info("execution Paused due to memory error\n");
			SetPaused(true);
		}
	}

	void Emulator::UIEvent(SDL_Event event) {
		if (headless)
			return;
		// std::lock_guard<decltype(access_mx)> access_lock(access_mx);
#ifndef CASIOEMU_CORE_WEB
		if (event.type == SDL_KEYDOWN) {
			if (event.key.keysym.sym == SDL_KeyCode::SDLK_F12) {
				if (event.key.keysym.mod & KMOD_CTRL) {
					if (recording_active.load()) {
						recording_stop_requested.store(true);
					}
					else {
						recording_requested.store(true);
					}
				}
				else {
					screenshot_requested.store(true);
				}
			}
		}
#endif
		switch (event.type) {
		case SDL_MOUSEBUTTONDOWN:
		case SDL_MOUSEBUTTONUP:
			if (emu_rect.w <= 0 || emu_rect.h <= 0) return;
			event.button.x -= emu_rect.x;
			event.button.x *= (float)interface_background.dest.w / emu_rect.w;
			event.button.y -= emu_rect.y;
			event.button.y *= (float)interface_background.dest.h / emu_rect.h;
			break;
		case SDL_FINGERDOWN:
		case SDL_FINGERUP: {
			if (emu_rect.w <= 0 || emu_rect.h <= 0) return;
			// std::swap(event.tfinger.x,event.tfinger.y);
			int w, h;
			SDL_GetWindowSize(window, &w, &h);
			event.tfinger.x *= w;
			event.tfinger.y *= h;

			event.tfinger.x -= emu_rect.x;
			event.tfinger.x *= (float)interface_background.dest.w / emu_rect.w;
			event.tfinger.y -= emu_rect.y;
			event.tfinger.y *= (float)interface_background.dest.h / emu_rect.h;
			break;
		}
		}
		chipset.UIEvent(event);
	}

	void Emulator::RunStartupScript() {
		if (argv_map.find("script") == argv_map.end())
			return;
	}

	void Emulator::SetupLuaAPI() {
	}

	void Emulator::SetupInternals() {
		chipset.SetupInternals();
	}

	void Emulator::LoadModelDefition() {
		std::string error;
		const bool loaded = model_resources
			? LoadModelInfoFromResourceStore(*model_resources, ModelDefinition, &error)
			: LoadModelInfoFromFolder(std::filesystem::path(model_path), ModelDefinition, nullptr, &error);
		if (!loaded)
			PANIC("Failed to load model configuration: %s", error.c_str());
	}

	std::string Emulator::GetModelFilePath(std::string relative_path) const {
		if (model_resources) return {};
		return
#ifdef __ANDROID__
		(SDL_AndroidGetExternalStoragePath() / std::filesystem::path(model_path) / relative_path).string();
#else
			(std::filesystem::path(model_path) / relative_path).string();
#endif
	}

	bool Emulator::HasModelResource(const std::string& name) const {
		if (model_resources) return model_resources->Exists(name);
		std::error_code ec;
		return std::filesystem::is_regular_file(GetModelFilePath(name), ec);
	}

	std::vector<std::uint8_t> Emulator::ReadModelResource(const std::string& name) const {
		if (model_resources) return model_resources->Read(name);
		std::ifstream stream(GetModelFilePath(name), std::ios::binary);
		if (!stream) throw std::runtime_error("Cannot open model resource: " + name);
		return {std::istreambuf_iterator<char>{stream}, std::istreambuf_iterator<char>{}};
	}

	void Emulator::WriteModelSessionResource(const std::string& name, const std::vector<std::uint8_t>& data) {
		if (model_resources) {
			model_resources->WriteSession(name, data);
			return;
		}
		std::ofstream stream(GetModelFilePath(name), std::ios::binary);
		if (!stream || !stream.write(reinterpret_cast<const char*>(data.data()), static_cast<std::streamsize>(data.size())))
			throw std::runtime_error("Cannot write model resource: " + name);
	}

	void Emulator::TimerCallback() {
		const std::lock_guard execution_lock(access_mx);
		if (reset_requested.exchange(false, std::memory_order_relaxed)) {
			chipset.Reset();
		}
		const int spd = speed_mode.load(std::memory_order_relaxed);
		const Uint64 speed_mult = (spd == 2) ? 4 : ((spd == 1) ? 2 : 1);
		if (hardware_id == HW_TI_MULTI_VIEW) {
			const auto elapsed = cycles.GetDelta() * speed_mult;
			if (Paused) { frame_cycle_remainder.store(0); return; }
			const auto total = frame_cycle_remainder.load() + elapsed;
			frame_cycle_remainder.store(total % 1000);
			for (Uint64 i = 0; i < total / 1000 && !Paused; ++i) chipset.RunTiMultiViewFrame();
			if (Paused) frame_cycle_remainder.store(0);
			return;
		}
		// std::lock_guard<decltype(access_mx)> access_lock(access_mx);
		if (IsEpsFamily(hardware_id)) {
			constexpr Uint64 cycles_per_eps_frame = 4000;
			const auto cycles_to_emulate = cycles.GetDelta() * speed_mult;
			if (Paused) {
				frame_cycle_remainder.store(0, std::memory_order_relaxed);
				eps_timer1_cycle_remainder.store(0, std::memory_order_relaxed);
				return;
			}
			frame_cycle_remainder.fetch_add(cycles_to_emulate, std::memory_order_relaxed);
			Uint64 frames_run = 0;
			while (frame_cycle_remainder.load(std::memory_order_relaxed) >= cycles_per_eps_frame) {
				if (Paused) {
					frame_cycle_remainder.store(0, std::memory_order_relaxed);
					eps_timer1_cycle_remainder.store(0, std::memory_order_relaxed);
					break;
				}
				uint32_t timer1_cycles = 0;
				if (eps_timer1_source_hz != 0) {
					const Uint64 timer1_numerator =
						eps_timer1_cycle_remainder.fetch_add(cycles_per_eps_frame * eps_timer1_source_hz,
							std::memory_order_relaxed) +
						cycles_per_eps_frame * eps_timer1_source_hz;
					timer1_cycles = static_cast<uint32_t>(timer1_numerator / cycles.cycles_per_second);
					eps_timer1_cycle_remainder.store(timer1_numerator % cycles.cycles_per_second,
						std::memory_order_relaxed);
				}
				if (chipset.RunEpsFrame(timer1_cycles)) {
					SetPaused(true);
					frame_cycle_remainder.store(0, std::memory_order_relaxed);
					eps_timer1_cycle_remainder.store(0, std::memory_order_relaxed);
					break;
				}
				frame_cycle_remainder.fetch_sub(cycles_per_eps_frame, std::memory_order_relaxed);
				++frames_run;
			}
			return;
		}

		Uint64 cycles_to_emulate = cycles.GetDelta() * speed_mult;
		for (Uint64 ix = 0; ix != cycles_to_emulate; ++ix)
			if (!Paused)
				Tick();
	}

	void Emulator::Repaint() {
		// std::lock_guard<decltype(access_mx)> access_lock(access_mx);
		// SDL_RenderPresent(renderer);
	}
	void Emulator::Frame() {
		if (headless)
			return;
		// std::lock_guard<decltype(access_mx)> access_lock(access_mx);
		const bool board_interface = !ModelDefinition.board_path.empty() &&
			interface_background.dest.w > 0 && interface_background.dest.h > 0;
		int win_w = 0, win_h = 0;
		SDL_GetWindowSize(window, &win_w, &win_h);
		int out_w = win_w, out_h = win_h;
		SDL_GetRendererOutputSize(renderer, &out_w, &out_h);
		const double dpi_scale_x = (win_w > 0) ? (static_cast<double>(out_w) / win_w) : 1.0;
		const double dpi_scale_y = (win_h > 0) ? (static_cast<double>(out_h) / win_h) : 1.0;

		int area_x = 0, area_y = 0, area_w = win_w, area_h = win_h;
#ifdef CASIOEMU_IOS
		{
			float safe_top = 0.0f, safe_bottom = 0.0f, safe_left = 0.0f, safe_right = 0.0f;
			casioemu::ios::GetSafeAreaInsets(safe_top, safe_bottom, safe_left, safe_right);
			const int safe_top_px = static_cast<int>(std::ceil(safe_top));
			const int top_reserve = (top_bar_size > 0) ? std::max(safe_top_px, top_bar_size + 4) : safe_top_px;
			const int bottom_reserve = static_cast<int>(std::ceil(safe_bottom));
			const int left_reserve = static_cast<int>(std::ceil(safe_left));
			const int right_reserve = static_cast<int>(std::ceil(safe_right));
			area_x = left_reserve;
			area_y = top_reserve;
			area_w = std::max(1, win_w - left_reserve - right_reserve);
			area_h = std::max(1, win_h - top_reserve - bottom_reserve);
			const bool studioActive = (win_w > win_h && (top_bar_size > 0 || HasOpenDebugWindow()));
			if (casioemu::ios::IsIpad()) {
				casioemu::ios::UpdateIpadStudioSplitOverlay(studioActive);
			}
			if (studioActive) {
				const double splitRatio = casioemu::ios::IsIpad()
				    ? static_cast<double>(casioemu::ios::GetIpadSplitRatio())
				    : 0.36;
				area_w = std::max(1, static_cast<int>(area_w * splitRatio));
			} else if (win_w > win_h && casioemu::ios::IsIpad()) {
				const int dockMode = casioemu::ios::GetIpadCalcDockMode();
				if (dockMode == 1) {
					area_w = std::max(1, static_cast<int>(area_w * 0.55));
				} else if (dockMode == 2) {
					const int dockedW = std::max(1, static_cast<int>(area_w * 0.55));
					area_x += (area_w - dockedW);
					area_w = dockedW;
				}
			}
		}
#endif

		if (board_interface) {
			auto wf = (double)area_w / interface_background.dest.w;
			auto hf = (double)area_h / interface_background.dest.h;
			auto uf = std::min(wf, hf);
			SDL_Rect dest_logical{};
			dest_logical.w = std::max(1, static_cast<int>(interface_background.dest.w * uf));
			dest_logical.h = std::max(1, static_cast<int>(interface_background.dest.h * uf));
			dest_logical.x = area_x + (area_w - dest_logical.w) / 2;
			dest_logical.y = area_y + (area_h - dest_logical.h) / 2;

			SDL_Rect dest_px{};
			dest_px.x = static_cast<int>(std::lround(dest_logical.x * dpi_scale_x));
			dest_px.y = static_cast<int>(std::lround(dest_logical.y * dpi_scale_y));
			dest_px.w = std::max(1, static_cast<int>(std::lround(dest_logical.w * dpi_scale_x)));
			dest_px.h = std::max(1, static_cast<int>(std::lround(dest_logical.h * dpi_scale_y)));
			auto uf_px = std::min((double)dest_px.w / interface_background.dest.w, (double)dest_px.h / interface_background.dest.h);

			bool face_available = true;
			if (interface_is_svg) {
				if (!scaled_interface_texture || scaled_interface_texture_w != dest_px.w || scaled_interface_texture_h != dest_px.h) {
					if (scaled_interface_texture)
						SDL_DestroyTexture(scaled_interface_texture);
					scaled_interface_texture = CreateSizedSvgTexture(renderer, interface_svg_data, dest_px.w, dest_px.h);
					scaled_interface_texture_w = dest_px.w;
					scaled_interface_texture_h = dest_px.h;
				}
				face_available = scaled_interface_texture != nullptr;
			}

			if (face_available) {
				SDL_SetRenderTarget(renderer, nullptr);
				SDL_RenderSetViewport(renderer, nullptr);
				SDL_RenderSetClipRect(renderer, nullptr);
				SDL_RenderSetScale(renderer, 1.0f, 1.0f);
#ifndef SINGLE_WINDOW
				SDL_SetRenderDrawColor(renderer, 0, 0, 0, 255);
				SDL_RenderClear(renderer);
#endif
				if (interface_is_svg) {
					SDL_SetTextureColorMod(scaled_interface_texture, 255, 255, 255);
					SDL_SetTextureAlphaMod(scaled_interface_texture, 255);
					SDL_RenderCopy(renderer, scaled_interface_texture, nullptr, &dest_px);
				}
				else {
					SDL_SetRenderDrawColor(renderer, 255, 255, 255, 255);
					SDL_RenderFillRect(renderer, &dest_px);
					SDL_SetTextureColorMod(interface_texture, 255, 255, 255);
					SDL_SetTextureAlphaMod(interface_texture, 255);
					SDL_Rect tmp = interface_background.src;
					SDL_RenderCopy(renderer, interface_texture, &tmp, &dest_px);
				}

				SDL_Rect old_viewport{};
				float old_scale_x = 1.0f, old_scale_y = 1.0f;
				SDL_RenderGetViewport(renderer, &old_viewport);
				SDL_RenderGetScale(renderer, &old_scale_x, &old_scale_y);
				SDL_RenderSetViewport(renderer, &dest_px);
				SDL_RenderSetScale(renderer, static_cast<float>(uf_px), static_cast<float>(uf_px));
				chipset.Frame();
				SDL_RenderSetScale(renderer, old_scale_x, old_scale_y);
				SDL_RenderSetViewport(renderer, &old_viewport);
				emu_rect = dest_logical;
				Repaint();
				return;
			}
		}

		const int render_target_w = interface_background.dest.w;
		const int render_target_h = interface_background.dest.h;

		// reuse cached render target texture `tx` with the same format as `interface_texture`
		if (!cached_frame_texture || cached_frame_w != render_target_w || cached_frame_h != render_target_h) {
			if (cached_frame_texture)
				SDL_DestroyTexture(cached_frame_texture);
			Uint32 format;
			SDL_QueryTexture(interface_texture, &format, nullptr, nullptr, nullptr);
			cached_frame_texture = SDL_CreateTexture(renderer, format, SDL_TEXTUREACCESS_TARGET, render_target_w, render_target_h);
			cached_frame_w = render_target_w;
			cached_frame_h = render_target_h;
		}
		SDL_Texture* tx = cached_frame_texture;

		// render on `tx`
		SDL_SetRenderTarget(renderer, tx);
		SDL_SetRenderDrawColor(renderer, 255, 255, 255, 255);
		SDL_RenderClear(renderer);
		SDL_SetTextureColorMod(interface_texture, 255, 255, 255);
		SDL_SetTextureAlphaMod(interface_texture, 255);
		SDL_Rect tmp = interface_background.src;
		SDL_RenderCopy(renderer, interface_texture, &tmp, nullptr);
		chipset.Frame();

		// resize and copy `tx` to screen
		SDL_SetRenderTarget(renderer, nullptr);
		SDL_RenderSetViewport(renderer, nullptr);
		SDL_RenderSetClipRect(renderer, nullptr);
		SDL_RenderSetScale(renderer, 1.0f, 1.0f);
#ifndef SINGLE_WINDOW
		SDL_SetRenderDrawColor(renderer, 0, 0, 0, 255);
		SDL_RenderClear(renderer);
#endif
		auto wf = (double)area_w / render_target_w;
		auto hf = (double)area_h / render_target_h;
		auto uf = std::min(wf, hf);
		SDL_Rect dest_logical{};
		dest_logical.w = std::max(1, static_cast<int>(render_target_w * uf));
		dest_logical.h = std::max(1, static_cast<int>(render_target_h * uf));
		dest_logical.x = area_x + (area_w - dest_logical.w) / 2;
		dest_logical.y = area_y + (area_h - dest_logical.h) / 2; // Centre it

		SDL_Rect dest_px{};
		dest_px.x = static_cast<int>(std::lround(dest_logical.x * dpi_scale_x));
		dest_px.y = static_cast<int>(std::lround(dest_logical.y * dpi_scale_y));
		dest_px.w = std::max(1, static_cast<int>(std::lround(dest_logical.w * dpi_scale_x)));
		dest_px.h = std::max(1, static_cast<int>(std::lround(dest_logical.h * dpi_scale_y)));

		SDL_RenderCopy(renderer, tx, nullptr, &dest_px);
		emu_rect = dest_logical;
		Repaint();
	}

	void Emulator::WindowResize(int _width, int _height) {
	}

	void Emulator::Tick() {
		if (reset_requested.exchange(false, std::memory_order_relaxed))
			chipset.Reset();
		chipset.Tick();
	}

	bool Emulator::Running() {
		return running;
	}

	bool Emulator::GetPaused() {
		return Paused.load(std::memory_order_relaxed);
	}

	void Emulator::StopExecution() {
		running = false;
		if (emu_tick_timer_id) {
			SDL_RemoveTimer(emu_tick_timer_id);
			emu_tick_timer_id = 0;
		}
		if (tick_thread && tick_thread->joinable())
			tick_thread->join();
		delete tick_thread;
		tick_thread = nullptr;
	}

	void Emulator::FlushPersistentState() {
		const std::lock_guard execution_lock(access_mx);
		chipset.FlushPersistentState();
	}

	void Emulator::Shutdown() {
		// std::lock_guard<decltype(access_mx)> access_lock(access_mx);

		running = false;
	}

	void Emulator::ExecuteCommand(std::string command) {
	}

	void Emulator::SetPaused(bool _paused) {
		const std::lock_guard execution_lock(access_mx);
		if (!_paused && chipset.t4x && chipset.t4x->LastDebugStop().stopped())
			chipset.t4x->RequestContinue();
		Paused.store(_paused, std::memory_order_relaxed);
	}

	void Emulator::Cycles::Setup(Uint64 _cycles_per_second, unsigned int _timer_interval) {
		ticks_now = 0;
		cycles_emulated = 0;
		cycles_per_second = _cycles_per_second;
		timer_interval = _timer_interval;
	}

	void Emulator::Cycles::Reset() {
		ticks_now = 0;
		cycles_emulated = 0;
	}

	Uint64 Emulator::Cycles::GetDelta() {
		ticks_now += timer_interval;
		Uint64 cycles_to_have_been_emulated_by_now = ticks_now * cycles_per_second / 1000;
		Uint64 diff = cycles_to_have_been_emulated_by_now - cycles_emulated;
		cycles_emulated = cycles_to_have_been_emulated_by_now;
		return diff;
	}

	SDL_Renderer* Emulator::GetRenderer() {
		return renderer;
	}

	SDL_Texture* Emulator::GetInterfaceTexture() {
		return interface_texture;
	}

	unsigned int Emulator::GetCyclesPerSecond() {
		return cycles.cycles_per_second;
	}

	void Emulator::SetClockSpeed(float speed) {
		const std::lock_guard execution_lock(access_mx);
		cycles.Setup((unsigned int)(cycles_per_second * speed), timer_interval);
		frame_cycle_remainder.store(0, std::memory_order_relaxed);
		eps_timer1_cycle_remainder.store(0, std::memory_order_relaxed);
	}

	FairRecursiveMutex::FairRecursiveMutex() : holding{}, recursive_count{} {
	}

	FairRecursiveMutex::~FairRecursiveMutex() {
		assert(0 == recursive_count);
	}

	void FairRecursiveMutex::lock() {
		std::unique_lock<std::mutex> lock(m);
		assert((holding == std::thread::id{}) == (recursive_count == 0));
		if (holding == std::this_thread::get_id()) {
			++recursive_count;
			return;
		}
		if (holding != std::thread::id{} or not waiting.empty()) {
			waiting.emplace();
			auto& c = waiting.back();
			c.wait(lock, [&] {
				assert(not waiting.empty());
				assert((holding == std::thread::id{}) == (recursive_count == 0));
				return recursive_count == 0 && &waiting.front() == &c;
				});
			waiting.pop();
		}
		assert(holding == std::thread::id{});
		assert(recursive_count == 0);
		holding = std::this_thread::get_id();
		recursive_count = 1;
	}

	void FairRecursiveMutex::unlock() {
		std::lock_guard<std::mutex> lock(m);
		assert(holding == std::this_thread::get_id());
		assert(recursive_count > 0);
		--recursive_count;
		if (recursive_count == 0) {
			holding = {};
			if (not waiting.empty())
				waiting.front().notify_one(); // the notify_one must be called while m is locked, otherwise the condition variable might be destroyed (as noted on https://en.cppreference.com/w/cpp/thread/condition_variable/notify_one)
		}
	}
} // namespace casioemu
