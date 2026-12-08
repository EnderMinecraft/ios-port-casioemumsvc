#include "Ui.hpp"
#include "hex.hpp"
#include "5800FileSystem.h"
#include "AddressWindow.h"
#include "BitmapViewer.h"
#include "CallAnalysis.h"
#include "Chipset/Chipset.hpp"
#include "Chipset/MMU.hpp"
#include "CodeViewer.hpp"
#include "Editors.h"
#include "HwController.h"
#include "Models.h"
#include "Hooks.h"
#include "Injector.hpp"
#include "LabelFile.h"
#include "LabelViewer.h"
#include "MemBreakPoint.hpp"
#include "ModelInfo.h"
#include "Random.hpp"
#include "RendererBackend.h"
#ifdef CASIOEMU_IOS
#include "IosPlatform.h"
static casioemu::ios::NativeToolMenuCallbacks g_iosToolCallbacks;
static bool g_hasIosToolCallbacks = false;
#endif
#include "Theme.h"
#include "VariableWindow.h"
#include "WatchWindow.hpp"
#ifndef CASIOEMU_CORE_WEB
#include "QrCodeWindow.h"
#endif
#ifndef TEST_BUILD
#include "Rop/RopCompilerUI.h"
#include "PluginLogWindow.hpp"
#include "SnapshotWindow.h"
#endif
#include "imgui/imgui.h"
#ifdef CASIOEMU_CORE_WEB
#include "WebDebuggerGui.h"
#else
#include "imgui/imgui_impl_sdl2.h"
#include "imgui/imgui_impl_sdlrenderer2.h"
#endif
#include <Gui.h>
#include <SDL.h>
#include <chrono>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <sstream>
#ifdef ENABLE_SENTRY
#include <sentry.h>
#endif
#include <sdl_win32_extra.h>
bool show_sentry_feedback = false;
char sentry_user_comments[1024] = "";
char sentry_user_email[128] = "";
char sentry_user_name[128] = "";

char* n_ram_buffer = 0;
casioemu::MMU* me_mmu = 0;
SDL_Window* window = 0;
SDL_Renderer* renderer = 0;

std::vector<Label> g_labels;

CodeViewer* code_viewer = 0;
Injector* injector = 0;
int top_bar_size = 0;
Breakpoints* membp = 0;
SnapshotWindow* snapshot_window = 0;

std::vector<UIWindow*> windows{};
UIWindow* g_activeStudioTab = nullptr;
static UIWindow* g_overlay_selected_window = nullptr;
static bool g_overlay_combo_open = false;
static bool g_overlay_combo_just_opened = false;
static bool g_overlay_collapsed = false;
static ImRect g_overlay_pill_rect{};

bool IsPointInOverlayPill(float x, float y) {
	return g_overlay_collapsed && g_overlay_pill_rect.Contains(ImVec2(x, y));
}

bool HasOpenDebugWindow() {
	for (auto* w : windows) {
		if (w && w->open) return true;
	}
	return false;
}

#ifdef CASIOEMU_CORE_WEB
SDL_Surface* background = nullptr;
SDL_Texture* bg_txt = nullptr;
#endif

static float GetStatusBarHeight() {
	return ImGui::GetFrameHeight() + 4.0f;
}

void RenderStatusBar() {
	ImGuiViewport* viewport = ImGui::GetMainViewport();
	float barHeight = GetStatusBarHeight();
	
	ImGui::SetNextWindowPos(ImVec2(viewport->Pos.x, viewport->Pos.y + viewport->Size.y - barHeight));
	ImGui::SetNextWindowSize(ImVec2(viewport->Size.x, barHeight));
	ImGui::PushStyleVar(ImGuiStyleVar_WindowPadding, ImVec2(8.0f, 2.0f));
#ifdef CASIOEMU_CORE_WEB
	ImVec4 statusBg = ImGui::GetStyle().Colors[ImGuiCol_WindowBg];
	statusBg.w = std::max(statusBg.w, 0.82f);
	ImGui::PushStyleColor(ImGuiCol_WindowBg, statusBg);
#else
	ImGui::PushStyleColor(ImGuiCol_WindowBg, ImVec4(0.08f, 0.08f, 0.12f, 1.0f));
#endif
	
	if (ImGui::Begin("##StatusBar", nullptr, 
		ImGuiWindowFlags_NoTitleBar | ImGuiWindowFlags_NoResize | 
		ImGuiWindowFlags_NoMove | ImGuiWindowFlags_NoScrollbar |
		ImGuiWindowFlags_NoDocking)) {
		
		// Run/Pause state status indicator
		if (m_emu->GetPaused()) {
			ImGui::TextColored(UIHelpers::kColorWarning, "\xe2\x8f\xb8 %s", "StatusBar.Paused"_lc);  // ⏸
		} else {
			ImGui::TextColored(UIHelpers::kColorSuccess, "\xe2\x96\xb6 %s", "StatusBar.Running"_lc); // ▶
		}
		
		ImGui::SameLine(0.0f, 20.0f);
		ImGui::TextDisabled("|");
		ImGui::SameLine(0.0f, 20.0f);
		
		// Current PC
		ImGui::Text("PC: %05X", pc_cache);
		
		ImGui::SameLine(0.0f, 20.0f);
		ImGui::TextDisabled("|");
		ImGui::SameLine(0.0f, 20.0f);
		
		// Breakpoints count
		int bpCount = code_viewer ? (int)code_viewer->GetBreakpointCount() : 0;
		ImGui::Text("BP: %d", bpCount);
	}
	ImGui::End();
	ImGui::PopStyleColor();
	ImGui::PopStyleVar();
}

static ImGuiID RenderDockSpace(float reservedBottom) {
	ImGuiViewport* viewport = ImGui::GetMainViewport();
	float dockHeight = viewport->Size.y - reservedBottom;
	if (dockHeight < 1.0f) dockHeight = 1.0f;

	ImGui::SetNextWindowPos(viewport->Pos);
	ImGui::SetNextWindowSize(ImVec2(viewport->Size.x, dockHeight));
	ImGui::SetNextWindowViewport(viewport->ID);
	ImGui::SetNextWindowBgAlpha(0.0f);
	ImGui::PushStyleVar(ImGuiStyleVar_WindowRounding, 0.0f);
	ImGui::PushStyleVar(ImGuiStyleVar_WindowBorderSize, 0.0f);
	ImGui::PushStyleVar(ImGuiStyleVar_WindowPadding, ImVec2(0.0f, 0.0f));
	ImGuiWindowFlags flags =
		ImGuiWindowFlags_NoDocking |
		ImGuiWindowFlags_NoTitleBar |
		ImGuiWindowFlags_NoCollapse |
		ImGuiWindowFlags_NoResize |
		ImGuiWindowFlags_NoMove |
		ImGuiWindowFlags_NoBringToFrontOnFocus |
		ImGuiWindowFlags_NoNavFocus |
		ImGuiWindowFlags_NoBackground;

	ImGui::Begin("##DebuggerDockSpaceHost", nullptr, flags);
	ImGuiID dockspace_id = ImGui::GetID("DebuggerDockSpace");
	ImGui::DockSpace(dockspace_id, ImVec2(0.0f, 0.0f), ImGuiDockNodeFlags_PassthruCentralNode);
	ImGui::End();
	ImGui::PopStyleVar(3);
	return dockspace_id;
}

static void RenderDebuggerGuiWindows() {
#ifdef CASIOEMU_IOS
	if (!ThemeManager::Instance().Settings().useClassicUi) {
		std::vector<UIWindow*> openWins;
		for (auto* w : windows) {
			if (w && w->open) openWins.push_back(w);
		}
		if (!openWins.empty()) {
			bool activeValid = false;
			for (auto* w : openWins) {
				if (w == g_activeStudioTab) { activeValid = true; break; }
			}
			if (!activeValid) g_activeStudioTab = openWins.front();

			const ImVec2 disp = ImGui::GetIO().DisplaySize;
			float iosTop = 0.0f, iosBottom = 0.0f, iosLeft = 0.0f, iosRight = 0.0f;
			casioemu::ios::GetSafeAreaInsets(iosTop, iosBottom, iosLeft, iosRight);
			const float minY = std::max(static_cast<float>(top_bar_size) + 4.0f, iosTop + 46.0f);
			const bool isLandscape = disp.x > disp.y;
			const float safeW = std::max(240.0f, disp.x - iosLeft - iosRight);
			const bool isIpad = casioemu::ios::IsIpad();
			const float splitRatio = isIpad ? casioemu::ios::GetIpadSplitRatio() : 0.36f;
			const float posX = isLandscape ? (iosLeft + safeW * splitRatio + (isIpad ? 12.0f : 8.0f)) : (iosLeft + 8.0f);
			const float maxW = std::max(240.0f, disp.x - iosRight - posX - 8.0f);
			const float tabBarH = ImGui::GetFrameHeight() + 10.0f;

			ImGui::SetNextWindowPos(ImVec2(posX, minY), ImGuiCond_Always);
			ImGui::SetNextWindowSize(ImVec2(maxW, tabBarH), ImGuiCond_Always);
			ImGui::PushStyleVar(ImGuiStyleVar_WindowPadding, ImVec2(6.0f, 4.0f));
			ImGui::PushStyleVar(ImGuiStyleVar_WindowRounding, 6.0f);
			if (ImGui::Begin("##IosStudioTabBar", nullptr,
			    ImGuiWindowFlags_NoTitleBar | ImGuiWindowFlags_NoResize | ImGuiWindowFlags_NoMove |
			    ImGuiWindowFlags_NoCollapse | ImGuiWindowFlags_NoScrollbar | ImGuiWindowFlags_NoDocking)) {
				if (m_emu) {
					const bool paused = m_emu->GetPaused();
					if (ImGui::SmallButton(paused ? "Run" : "Pause")) {
						m_emu->SetPaused(!paused);
						casioemu::ios::RefreshIpadQuickPill();
					}
					if (paused) {
						ImGui::SameLine();
						if (ImGui::SmallButton("Step")) {
							if (code_viewer) code_viewer->RequestStep();
						}
					}
					if (isIpad && isLandscape) {
						ImGui::SameLine();
						const bool expanded = (splitRatio < 0.1f);
						if (ImGui::SmallButton(expanded ? "Split" : "Full")) {
							casioemu::ios::SetIpadSplitRatio(expanded ? 0.38f : 0.0f);
						}
					}
					ImGui::SameLine();
					ImGui::TextDisabled("|");
					ImGui::SameLine();
				}
				for (size_t i = 0; i < openWins.size(); ++i) {
					UIWindow* w = openWins[i];
					if (i > 0) ImGui::SameLine(0.0f, 6.0f);
					ImGui::PushID(w);
					const bool isActive = (w == g_activeStudioTab);
					if (isActive) {
						ImGui::PushStyleColor(ImGuiCol_Button, ImGui::GetStyle().Colors[ImGuiCol_ButtonActive]);
					}
					const char* label = (w->name && w->name[0]) ? w->name : "Tool";
					if (ImGui::SmallButton(label)) {
						g_activeStudioTab = w;
					}
					if (isActive) ImGui::PopStyleColor();
					ImGui::SameLine(0.0f, 2.0f);
					if (ImGui::SmallButton("x")) {
						w->open = false;
						if (g_activeStudioTab == w) g_activeStudioTab = nullptr;
					}
					ImGui::PopID();
				}
			}
			ImGui::End();
			ImGui::PopStyleVar(2);

			if (g_activeStudioTab && g_activeStudioTab->open) {
				g_activeStudioTab->Render();
			}
		}
		return;
	}
#endif
#ifndef CASIOEMU_MOBILE
	ImGuiID dockspace_id = RenderDockSpace(GetStatusBarHeight());
#endif
	for (auto win : windows) {
#ifndef CASIOEMU_MOBILE
		if (dockspace_id != 0) {
			ImGui::SetNextWindowDockID(dockspace_id, ImGuiCond_FirstUseEver);
		}
#endif
		win->Render();
	}

#ifndef CASIOEMU_MOBILE
	RenderStatusBar();
#endif

	//	ImGui::Begin("Testing");
	//	if (ImGui::Button("Crash"_lc)) {
	//		throw 0;
	//	}
	//	// --- 新增：手动反馈选项 ---
	// #ifdef ENABLE_SENTRY
	//	ImGui::SameLine(); // 放在 Crash 按钮旁边
	//	if (ImGui::Button("Send Feedback"_lc)) {
	//		// 重置之前的输入内容
	//		memset(sentry_user_comments, 0, sizeof(sentry_user_comments));
	//		show_sentry_feedback = true;
	//	}
	// #endif
	//	ImGui::End();
	//	// --- Sentry 反馈对话框逻辑 ---
	// #ifdef ENABLE_SENTRY
	//	if (show_sentry_feedback) {
	//		// 确保每一帧都调用 OpenPopup，直到它真正打开
	//		ImGui::OpenPopup("User Feedback");
	//	}
	//
	//	// 使用 Modal 窗口确保反馈过程不被打断
	//	if (ImGui::BeginPopupModal("User Feedback", &show_sentry_feedback, ImGuiWindowFlags_AlwaysAutoResize)) {
	//		ImGui::Text("Help us improve CasioEmuMsvc!");
	//		ImGui::Separator();
	//
	//		ImGui::Text("Email (Optional):");
	//		ImGui::InputText("##email", sentry_user_email, IM_ARRAYSIZE(sentry_user_email));
	//
	//		ImGui::Text("What happened?");
	//		ImGui::InputTextMultiline("##comments", sentry_user_comments, IM_ARRAYSIZE(sentry_user_comments),
	//			ImVec2(350, 120), ImGuiInputTextFlags_AllowTabInput);
	//
	//		if (ImGui::Button("Submit", ImVec2(120, 0))) {
	//			auto uuid = Binary::LoadOrInit("uuid.bin", util::Random::getRandomObject<sentry_uuid_t>());
	//			char buf[37]{};
	//			sentry_uuid_as_string(&uuid, buf);
	//			sentry_value_t feedback = sentry_value_new_feedback(sentry_user_comments, sentry_user_email, buf, 0);
	//			sentry_capture_feedback(feedback);
	//
	//			show_sentry_feedback = false;
	//			ImGui::CloseCurrentPopup();
	//		}
	//
	//		ImGui::SameLine();
	//		if (ImGui::Button("Cancel", ImVec2(120, 0))) {
	//			show_sentry_feedback = false;
	//			ImGui::CloseCurrentPopup();
	//		}
	//		ImGui::EndPopup();
	//	}
	// #endif

#ifdef SINGLE_WINDOW
#ifdef CASIOEMU_IOS
	const bool classicUi = ThemeManager::Instance().Settings().useClassicUi;
	static bool s_initUiMode = false;
	static bool s_lastClassicUi = false;
	if (!s_initUiMode) {
		s_initUiMode = true;
		s_lastClassicUi = classicUi;
	} else if (s_lastClassicUi != classicUi) {
		s_lastClassicUi = classicUi;
		if (g_hasIosToolCallbacks) {
			if (classicUi) {
				casioemu::ios::HideNativeToolPill(false);
			} else {
				casioemu::ios::ShowNativeToolPill(g_iosToolCallbacks);
			}
		}
	}
	if (!classicUi) {
		// Native UIKit pull-down pill handles emulation controls on iOS; hide ImGui Overlay bar.
		top_bar_size = 0;
		g_overlay_pill_rect = ImRect();
	} else
#endif
	{
	auto& tm = ThemeManager::Instance();
	float safeLeft = tm.padding * 1.5f;
	float safeTop = tm.padding * 1.5f;
	float safeRight = tm.padding * 1.5f;
#ifdef CASIOEMU_IOS
	float iosTop = 0.0f, iosBottom = 0.0f, iosLeft = 0.0f, iosRight = 0.0f;
	casioemu::ios::GetSafeAreaInsets(iosTop, iosBottom, iosLeft, iosRight);
	safeTop = std::max(safeTop, iosTop + tm.padding * 0.5f);
	safeLeft = std::max(safeLeft, iosLeft + tm.padding);
	safeRight = std::max(safeRight, iosRight + tm.padding);
#endif
	float displayWidth = ImGui::GetIO().DisplaySize.x;

	if (g_overlay_collapsed) {
		float pillW = std::max(68.0f, tm.buttonHeight * 1.9f);
		float pillH = tm.buttonHeight * 0.95f;
		float pillX = displayWidth - safeRight - pillW - tm.padding;
		float pillY = safeTop;
		ImGui::SetNextWindowPos(ImVec2(pillX, pillY), ImGuiCond_Always);
		ImGui::SetNextWindowBgAlpha(0.55f);
		ImGui::Begin("Overlay", nullptr,
			ImGuiWindowFlags_NoDecoration |
			ImGuiWindowFlags_NoDocking |
			ImGuiWindowFlags_AlwaysAutoResize |
			ImGuiWindowFlags_NoTitleBar |
			ImGuiWindowFlags_NoMove);
		if (ImGui::Button("Tools", ImVec2(pillW, pillH))) {
			g_overlay_collapsed = false;
		}
		ImVec2 wpos = ImGui::GetWindowPos();
		ImVec2 wsz = ImGui::GetWindowSize();
		g_overlay_pill_rect = ImRect(wpos, ImVec2(wpos.x + wsz.x, wpos.y + wsz.y));
		top_bar_size = 0;
		ImGui::End();
	} else {
		g_overlay_pill_rect = ImRect();
		ImGui::SetNextWindowBgAlpha(0.0f);
		ImGui::Begin("Overlay", nullptr,
			ImGuiWindowFlags_NoDecoration |
			ImGuiWindowFlags_NoDocking |
			ImGuiWindowFlags_AlwaysAutoResize |
			ImGuiWindowFlags_NoBackground |
			ImGuiWindowFlags_NoTitleBar |
			ImGuiWindowFlags_NoMove);
		ImGui::SetWindowPos(ImVec2(safeLeft, safeTop));

		float totalWidth = displayWidth - safeLeft - safeRight;
		float spacingBetweenElements = tm.padding * 1.2f;
		float buttonWidth = (totalWidth - spacingBetweenElements * 3) * 0.19f;
		float comboWidth = totalWidth - (buttonWidth * 3) - (spacingBetweenElements * 3);

		ImVec2 comboScreenPos = ImGui::GetCursorScreenPos();
		ImVec2 comboSize(comboWidth, tm.buttonHeight * 1.2f);
		if (ImGui::Button(g_overlay_selected_window ? g_overlay_selected_window->name : "##cb_empty", comboSize)) {
			g_overlay_combo_open = !g_overlay_combo_open;
			g_overlay_combo_just_opened = g_overlay_combo_open;
		}
		{
			ImDrawList* dl = ImGui::GetWindowDrawList();
			float arrowH = ImGui::GetFontSize() * 0.32f;
			float arrowW = arrowH * 1.6f;
			float cx = comboScreenPos.x + comboSize.x - arrowW - tm.padding * 1.5f;
			float cy = comboScreenPos.y + comboSize.y * 0.5f;
			ImU32 col = ImGui::GetColorU32(ImGuiCol_Text);
			if (g_overlay_combo_open) {
				dl->AddTriangleFilled(ImVec2(cx, cy + arrowH * 0.5f),
					ImVec2(cx + arrowW, cy + arrowH * 0.5f),
					ImVec2(cx + arrowW * 0.5f, cy - arrowH * 0.5f), col);
			} else {
				dl->AddTriangleFilled(ImVec2(cx, cy - arrowH * 0.5f),
					ImVec2(cx + arrowW, cy - arrowH * 0.5f),
					ImVec2(cx + arrowW * 0.5f, cy + arrowH * 0.5f), col);
			}
		}
		if (g_overlay_combo_open) {
			float dropdownY = comboScreenPos.y + comboSize.y;
			float maxPopupHeight = ImGui::GetIO().DisplaySize.y - dropdownY - tm.padding * 2.0f;
#ifdef CASIOEMU_IOS
			maxPopupHeight -= iosBottom;
#endif
			ImGui::SetNextWindowPos(ImVec2(comboScreenPos.x, dropdownY));
			ImGui::SetNextWindowSize(ImVec2(comboWidth, 0));
			ImGui::SetNextWindowSizeConstraints(ImVec2(comboWidth, 0), ImVec2(comboWidth, std::max(maxPopupHeight, tm.buttonHeight * 3.0f)));
			ImGui::PushStyleVar(ImGuiStyleVar_ItemSpacing, ImVec2(tm.padding, tm.padding * 1.2f));
			ImGui::PushStyleVar(ImGuiStyleVar_FramePadding, ImVec2(tm.padding, tm.padding * 0.9f));
			ImGui::PushStyleVar(ImGuiStyleVar_ScrollbarSize, tm.padding * 2.2f);
			if (ImGui::Begin("##cb_dropdown", nullptr,
				ImGuiWindowFlags_NoTitleBar | ImGuiWindowFlags_NoResize |
				ImGuiWindowFlags_NoMove | ImGuiWindowFlags_NoDocking |
				ImGuiWindowFlags_NoSavedSettings |
				ImGuiWindowFlags_AlwaysVerticalScrollbar)) {
				ImGui::BringWindowToDisplayFront(ImGui::GetCurrentWindow());
				static ImVec2 outsideClickStartPos;
				if (ImGui::IsMouseClicked(ImGuiMouseButton_Left) &&
					!ImGui::IsWindowHovered(ImGuiHoveredFlags_AllowWhenBlockedByPopup)) {
					outsideClickStartPos = ImGui::GetMousePos();
				}
				bool clickedOutside = false;
				if (!g_overlay_combo_just_opened &&
					!ImGui::IsWindowHovered(ImGuiHoveredFlags_AllowWhenBlockedByPopup) &&
					ImGui::IsMouseReleased(ImGuiMouseButton_Left)) {
					ImVec2 delta = ImVec2(
						ImGui::GetMousePos().x - outsideClickStartPos.x,
						ImGui::GetMousePos().y - outsideClickStartPos.y);
					constexpr float kTapMoveThreshold = 10.0f;
					if (delta.x * delta.x + delta.y * delta.y <= kTapMoveThreshold * kTapMoveThreshold) {
						clickedOutside = true;
					}
				}
				for (auto* w : windows) {
					if (!w) continue;
					bool is_selected = (g_overlay_selected_window == w);
					if (ImGui::Selectable(w->name, is_selected)) {
						g_overlay_selected_window = w;
						g_overlay_combo_open = false;
					}
				}
				if (clickedOutside) g_overlay_combo_open = false;
				g_overlay_combo_just_opened = false;
	g_overlay_collapsed = false;
	g_overlay_pill_rect = ImRect();
			}
			ImGui::End();
			ImGui::PopStyleVar(3);
		}

		ImGui::SameLine(0, spacingBetweenElements);
		ImVec2 buttonSize(buttonWidth, tm.buttonHeight * 1.2f);
		if (ImGui::Button("Open", buttonSize)) {
			if (g_overlay_selected_window != nullptr)
				g_overlay_selected_window->open = true;
		}

		ImGui::SameLine(0, spacingBetweenElements);
		if (ImGui::Button("Close all", buttonSize)) {
			for (auto& win : windows) {
				win->open = false;
			}
		}

		ImGui::SameLine(0, spacingBetweenElements);
		if (ImGui::Button("Menu", buttonSize)) {
			for (auto& win : windows) {
				win->open = false;
			}
			if (m_emu) {
				m_emu->RequestReturnToMenu();
				m_emu->Shutdown();
			}
		}

		// Row 2: Quick controls
		float quickW = (totalWidth - spacingBetweenElements * 4) / 5.0f;
		ImVec2 quickSize(quickW, tm.buttonHeight * 0.95f);
		bool paused = m_emu ? m_emu->GetPaused() : false;
		if (ImGui::Button(paused ? "Resume" : "Pause", quickSize)) {
			if (m_emu) m_emu->SetPaused(!paused);
		}
		ImGui::SameLine(0, spacingBetweenElements);
		if (ImGui::Button("Reset", quickSize)) {
			if (m_emu) m_emu->RequestReset();
		}
		ImGui::SameLine(0, spacingBetweenElements);
		int spd = m_emu ? m_emu->GetSpeedMode() : 0;
		const char* spdLabel = (spd == 2) ? "4x" : ((spd == 1) ? "2x" : "1x");
		if (ImGui::Button(spdLabel, quickSize)) {
			if (m_emu) m_emu->CycleSpeedMode();
		}
		ImGui::SameLine(0, spacingBetweenElements);
		if (ImGui::Button("Shot", quickSize)) {
			if (m_emu) m_emu->screenshot_requested.store(true);
		}
		ImGui::SameLine(0, spacingBetweenElements);
		if (ImGui::Button("Hide", quickSize)) {
			g_overlay_combo_open = false;
			g_overlay_collapsed = true;
		}

		top_bar_size = static_cast<int>(ImGui::GetWindowPos().y + ImGui::GetWindowSize().y);
		ImGui::End();
	}
	}
#endif
}

void gui_loop() {
	if (!m_emu->Running())
		return;

	ImGuiIO& io = ImGui::GetIO();

#ifdef CASIOEMU_MOBILE
	ThemeManager::Instance().UpdateUIScale();
#endif

#ifndef CASIOEMU_CORE_WEB
	ImGui_ImplSDLRenderer2_NewFrame();
	ImGui_ImplSDL2_NewFrame();
#endif
	ImGui::NewFrame();
	RenderDebuggerGuiWindows();
	ImGui::Render();
#ifndef CASIOEMU_CORE_WEB
#ifdef SINGLE_WINDOW
	ImGui_ImplSDLRenderer2_RenderDrawData(ImGui::GetDrawData());
#else
	ImGui_ImplSDLRenderer2_RenderDrawData(ImGui::GetDrawData());
	SDL_RenderPresent(renderer);
#endif
#endif
}

static CodeViewer* CreateDebuggerGuiWindows() {
	while (!me_mmu && !m_emu->chipset.t4x)
		std::this_thread::sleep_for(std::chrono::microseconds(1));
	const bool multiview = m_emu->chipset.t4x != nullptr;
	const bool nx_tools = !casioemu::IsEpsFamily(m_emu->hardware_id) && !multiview;
	std::filesystem::path label_file = m_emu->GetModelFilePath("labels.txt");
	if (!label_file.empty() && std::filesystem::exists(label_file))
		g_labels = parseFile(label_file.string());
	else if (!m_emu->IsMemoryModel())
		std::cout << "[Warning] " << label_file.string() << " doesn't exist. You can consider create one for better debugging experiences. Format: address(0x1234),func name(can be quoted)\n";

	if (m_emu->hardware_id == casioemu::HW_FX_5800P) {
		windows.push_back(CreateFx5800FileSystem());
	}

	if (m_emu->hardware_id != casioemu::HW_SOLARII && nx_tools) {
		windows.push_back(new VariableWindow());
	}

	windows.push_back(new HwController());
	if (!multiview) windows.push_back(new LabelViewer());
	auto* watch_window = new WatchWindow();
	windows.push_back(watch_window);
	windows.push_back(CreateCallAnalysisWindow());
	windows.push_back(code_viewer = new CodeViewer());
	m_emu->chipset.on_rom_changed = [] { if (code_viewer) code_viewer->PrepareDisasm(); };
	if (nx_tools)
		windows.push_back(injector = new Injector());
	membp = new Breakpoints();
	windows.push_back(membp);
	if (!multiview) windows.push_back(CreateAddressWindow());
	if (nx_tools) {
#if !defined(TEST_BUILD)
		windows.push_back(CreateRopCompilerWindow());
#endif
	}
#if !defined(TEST_BUILD) && !defined(CASIOEMU_CORE_WEB)
	windows.push_back(new PluginLogWindow());
#endif
#if !defined(TEST_BUILD)
	windows.push_back(snapshot_window = static_cast<SnapshotWindow*>(CreateSnapshotWindow()));
#endif
#ifndef CASIOEMU_CORE_WEB
	if (nx_tools)
		windows.push_back(new QrCodeWindow());
#endif
	windows.push_back(MakeThemeWindow());
	if (!multiview) {
		auto* bitmap_window = CreateBitmapViewer();
		windows.push_back(bitmap_window);
	}
	for (auto item : GetEditors()) {
		windows.push_back(item);
	}

#ifdef CASIOEMU_MOBILE
	for (auto item : windows) {
		item->open = false;
	}
#endif

	return 0;
}

#ifndef CASIOEMU_CORE_WEB
CodeViewer* test_gui(bool* guiCreated, SDL_Window* wnd, SDL_Renderer* rnd) {
	SDL_SetHint(SDL_HINT_IME_SHOW_UI, "1");

#ifdef SINGLE_WINDOW
	window = wnd;
	renderer = rnd;
#else
#ifdef CASIOEMU_MOBILE
	window = SDL_CreateWindow("CasioEmuMsvc Debugger",
		SDL_WINDOWPOS_CENTERED,
		SDL_WINDOWPOS_CENTERED,
		(int)ThemeManager::Instance().windowWidth,
		(int)ThemeManager::Instance().windowHeight,
		SDL_WINDOW_RESIZABLE);
#else
	int winX = ThemeManager::Instance().Settings().windowX;
	int winY = ThemeManager::Instance().Settings().windowY;
	int winW = ThemeManager::Instance().Settings().windowW;
	int winH = ThemeManager::Instance().Settings().windowH;

	SDL_Rect bounds;
	if (SDL_GetDisplayUsableBounds(0, &bounds) == 0) {
		if (winW > bounds.w) winW = bounds.w;
		if (winH > bounds.h) winH = bounds.h;

		if (winX != SDL_WINDOWPOS_CENTERED) {
			if (winX < bounds.x) winX = bounds.x;
			if (winX + winW > bounds.x + bounds.w) winX = bounds.x + bounds.w - winW;
		}
		if (winY != SDL_WINDOWPOS_CENTERED) {
			if (winY < bounds.y) winY = bounds.y;
			if (winY + winH > bounds.y + bounds.h) winY = bounds.y + bounds.h - winH;
		}
	}

	window = SDL_CreateWindow("CasioEmuMsvc Debugger",
		winX,
		winY,
		winW, winH,
		SDL_WINDOW_RESIZABLE);
#endif
#ifdef _WIN32
	EnableDarkTitleBar(GetSDLWindowHandle(window));
#endif
	casioemu::SetPreferredRendererDriverHint();
	renderer = SDL_CreateRenderer(window, -1,
		SDL_RENDERER_PRESENTVSYNC | SDL_RENDERER_ACCELERATED);
#endif

	if (renderer == nullptr) {
		SDL_Log("Error creating SDL_Renderer!");
		return 0;
	}

	IMGUI_CHECKVERSION();
	ImGui::CreateContext();
	ImGuiIO& io = ImGui::GetIO();

#ifdef CASIOEMU_MOBILE
	ThemeManager::Instance().UpdateUIScale();
#endif

	// RebuildFont();
	// SetupDefaultTheme();

	io.WantCaptureKeyboard = true;
	io.ConfigFlags |= ImGuiConfigFlags_NavEnableKeyboard;
	io.ConfigFlags |= ImGuiConfigFlags_DockingEnable;

	ImGui_ImplSDL2_InitForSDLRenderer(window, renderer);
	ImGui_ImplSDLRenderer2_Init(renderer);

	ThemeManager::Instance().RequestFontRebuild();
	ThemeManager::Instance().ProcessFontRebuild();

	if (guiCreated)
		*guiCreated = true;
	CodeViewer* cv = CreateDebuggerGuiWindows();
#ifdef CASIOEMU_IOS
	{
		casioemu::ios::NativeToolMenuCallbacks cb;
		for (auto* w : windows) {
			cb.toolNames.push_back(w && w->name ? w->name : "Tool");
		}
		cb.isToolOpen = [](int idx) -> bool {
			return (idx >= 0 && idx < static_cast<int>(windows.size()) && windows[idx]) ? windows[idx]->open : false;
		};
		cb.toggleTool = [](int idx) {
			if (idx >= 0 && idx < static_cast<int>(windows.size()) && windows[idx]) {
				windows[idx]->open = !windows[idx]->open;
				if (windows[idx]->open) {
					windows[idx]->BringToFront();
					g_activeStudioTab = windows[idx];
				} else if (g_activeStudioTab == windows[idx]) {
					g_activeStudioTab = nullptr;
				}
			}
		};
		cb.closeAllTools = []() {
			for (auto* w : windows) { if (w) w->open = false; }
		};
		cb.returnToMenu = []() {
			for (auto* w : windows) { if (w) w->open = false; }
			if (m_emu) { m_emu->RequestReturnToMenu(); m_emu->Shutdown(); }
		};
		cb.isPaused = []() -> bool {
			return m_emu ? m_emu->GetPaused() : false;
		};
		cb.togglePause = []() {
			if (m_emu) m_emu->SetPaused(!m_emu->GetPaused());
		};
		cb.resetEmulator = []() {
			if (m_emu) m_emu->RequestReset();
		};
		cb.getSpeedMode = []() -> int {
			return m_emu ? m_emu->GetSpeedMode() : 0;
		};
		cb.cycleSpeedMode = []() {
			if (m_emu) m_emu->CycleSpeedMode();
		};
		cb.takeScreenshot = []() {
			if (m_emu) m_emu->screenshot_requested.store(true);
		};
		cb.getQrSnapshot = []() -> casioemu::ios::NativeQrSnapshot {
			casioemu::ios::NativeQrSnapshot out;
			if (!m_emu) return out;
			m_emu->qr_code.Poll(*m_emu);
			const auto qr = m_emu->qr_code.GetState();
			out.active = qr.Active;
			out.complete = qr.Complete;
			out.version = qr.Version;
			out.data = qr.Data;
			out.pageData = qr.RealCurrentPageData;
			return out;
		};
		cb.getLabels = []() -> std::vector<casioemu::ios::NativeLabelItem> {
			std::vector<casioemu::ios::NativeLabelItem> out;
			if (!m_emu) return out;
			auto labels = casioemu::GetCommonMemLabels(m_emu->hardware_id);
			std::sort(labels.begin(), labels.end());
			for (const auto& lb : labels) {
				out.push_back({static_cast<uint32_t>(lb.start), lb.desc});
			}
			return out;
		};
		cb.jumpToAddress = [](uint32_t addr, bool toMemory) {
			if (toMemory) {
				UIHelpers::JumpToMemory(addr);
			} else if (code_viewer) {
				code_viewer->JumpTo(addr);
				code_viewer->BringToFront();
			}
		};
		cb.getLogs = []() -> std::string {
#ifndef TEST_BUILD
			return g_PluginLoadLog;
#else
			return {};
#endif
		};
		cb.getHwState = []() -> casioemu::ios::NativeHwState {
			casioemu::ios::NativeHwState st;
			if (m_emu) {
				st.batteryVoltage = m_emu->BatteryVoltage;
				st.solarVoltage = m_emu->SolarPanelVoltage;
			}
			st.audioEnable = audio_enable;
			st.residualEnabled = screen_residual_enabled;
			st.residualAlpha = screen_residual_alpha_scale;
			return st;
		};
		cb.setHwState = [](const casioemu::ios::NativeHwState& st) {
			if (m_emu) {
				m_emu->BatteryVoltage = st.batteryVoltage;
				m_emu->SolarPanelVoltage = st.solarVoltage;
			}
			audio_enable = st.audioEnable;
			screen_residual_enabled = st.residualEnabled;
			screen_residual_alpha_scale = st.residualAlpha;
		};
		g_iosToolCallbacks = cb;
		g_hasIosToolCallbacks = true;
		if (!ThemeManager::Instance().Settings().useClassicUi) {
			casioemu::ios::ShowNativeToolPill(cb);
		}
	}
#endif
	return cv;
}
#endif

#ifdef CASIOEMU_CORE_WEB
void InitWebDebuggerGuiWindows() {
	if (windows.empty()) {
		CreateDebuggerGuiWindows();
	}
}

void RenderWebDebuggerGuiWindows() {
	RenderDebuggerGuiWindows();
}

void CleanupWebDebuggerGuiWindows() {
	for (auto* win : windows) {
		delete win;
	}
	windows.clear();
	code_viewer = nullptr;
	injector = nullptr;
	membp = nullptr;
	g_labels.clear();
	g_overlay_selected_window = nullptr;
	g_activeStudioTab = nullptr;
	g_overlay_combo_open = false;
	g_overlay_combo_just_opened = false;
	g_overlay_collapsed = false;
	g_overlay_pill_rect = ImRect();
	top_bar_size = 0;
}
#endif

namespace UIHelpers {

	void JumpToMemory(uint32_t addr) {
		if (m_emu->chipset.t4x) {
			const char* name = addr < 64 ? "T4x Registers (nibbles)" :
				addr >= 0x100 && addr < 0x500 ? "T4x WRAM (nibbles)" :
				addr >= 0x1000 && addr < 0x2000 ? "T4x DRAM (bytes)" : nullptr;
			if (name) for (auto* win : windows) if (strcmp(win->name, name) == 0) {
				win->GotoMemoryAddress(addr); return;
			}
			return;
		}
		// Prefer the "Ram" window; fall back to any window that overrides GotoMemoryAddress.
		UIWindow* fallback = nullptr;
		for (auto* win : windows) {
			const char* n = win->name;
			if (n && strcmp(n, "Ram") == 0) {
				win->GotoMemoryAddress(addr);
				win->BringToFront();
				return;
			}
			// Track first editor-like window as fallback
			if (!fallback && n && (strcmp(n, "Rom") == 0 || strcmp(n, "All") == 0
				|| strcmp(n, "PRam") == 0 || strcmp(n, "Flash") == 0)) {
				fallback = win;
			}
		}
		if (fallback) {
			fallback->GotoMemoryAddress(addr);
			fallback->BringToFront();
		}
	}

	void ClickableAddress(uint32_t addr, JumpTarget defaultTarget) {
		char addrLabel[16];
		snprintf(addrLabel, sizeof(addrLabel), "%05X", addr);
		ImGui::PushID(addrLabel);
		const ImVec2 textSize = ImGui::CalcTextSize(addrLabel);
		const ImVec2 textPos = ImGui::GetCursorScreenPos();
		ImGui::InvisibleButton("##clickable_address", textSize);
		const bool hovered = ImGui::IsItemHovered();
		const bool leftClicked = ImGui::IsItemClicked(ImGuiMouseButton_Left);
		const bool rightClicked = ImGui::IsItemClicked(ImGuiMouseButton_Right);
		ImDrawList* drawList = ImGui::GetWindowDrawList();
		const ImU32 textColor = ImGui::GetColorU32(hovered ? ImVec4(0.55f, 0.72f, 1.0f, 1.0f) : kColorInfo);
		drawList->AddText(textPos, textColor, addrLabel);
		if (hovered) {
			const float underlineY = textPos.y + textSize.y;
			drawList->AddLine(ImVec2(textPos.x, underlineY), ImVec2(textPos.x + textSize.x, underlineY), textColor);
		}

		if (hovered) {
			ImGui::SetMouseCursor(ImGuiMouseCursor_Hand);
			ImGui::BeginTooltip();
			if (defaultTarget == JumpTarget::Code) {
				ImGui::Text("ClickableAddress.CodeJumpTooltip"_lc, addr);
				ImGui::TextDisabled("%s", "ClickableAddress.RightClickHint"_lc);
			} else if (defaultTarget == JumpTarget::Memory) {
				ImGui::Text("ClickableAddress.MemJumpTooltip"_lc, addr);
				ImGui::TextDisabled("%s", "ClickableAddress.RightClickHint"_lc);
			} else {
				ImGui::Text("ClickableAddress.BothTooltip"_lc, addr);
			}
			ImGui::EndTooltip();
		}

		// Left-click: default action
		if (leftClicked) {
			if (defaultTarget == JumpTarget::Code || defaultTarget == JumpTarget::Both) {
				if (code_viewer) {
					code_viewer->JumpTo(addr);
					code_viewer->BringToFront();
				}
			} else {
				JumpToMemory(addr);
			}
		}

		// Right-click: context menu with both options
		char popupId[32];
		snprintf(popupId, sizeof(popupId), "##ca_popup_%05X", addr);
		if (rightClicked) {
			ImGui::OpenPopup(popupId);
		}
		if (ImGui::BeginPopup(popupId)) {
			ImGui::TextDisabled("0x%05X", addr);
			ImGui::Separator();
			if (ImGui::MenuItem("ClickableAddress.CodeJump"_lc)) {
				if (code_viewer) {
					code_viewer->JumpTo(addr);
					code_viewer->BringToFront();
				}
			}
			if (ImGui::MenuItem("ClickableAddress.MemJump"_lc)) {
				JumpToMemory(addr);
			}
			ImGui::EndPopup();
		}
		ImGui::PopID();
	}
}


void gui_cleanup_session() {
#ifdef CASIOEMU_IOS
	g_hasIosToolCallbacks = false;
	casioemu::ios::HideNativeToolPill(!ThemeManager::Instance().Settings().useClassicUi);
#endif
#ifndef CASIOEMU_CORE_WEB
	ClearAllHooks();
	for (auto* win : windows) {
		delete win;
	}
	windows.clear();
	g_labels.clear();
	g_overlay_selected_window = nullptr;
	g_overlay_combo_open = false;
	g_overlay_combo_just_opened = false;
	g_overlay_collapsed = false;
	g_overlay_pill_rect = ImRect();
	code_viewer = nullptr;
	snapshot_window = nullptr;
	injector = nullptr;
	membp = nullptr;
	me_mmu = nullptr;
	m_emu = nullptr;
	n_ram_buffer = nullptr;
	top_bar_size = 0;

	ImGui_ImplSDLRenderer2_Shutdown();
	ImGui_ImplSDL2_Shutdown();
	ImGui::DestroyContext();

#ifndef SINGLE_WINDOW
	if (renderer) {
		SDL_DestroyRenderer(renderer);
	}
	if (window) {
		SDL_DestroyWindow(window);
	}
#endif
	renderer = nullptr;
	window = nullptr;
#else
	CleanupWebDebuggerGuiWindows();
#endif
}

void gui_cleanup() {
#ifndef CASIOEMU_CORE_WEB
#ifndef CASIOEMU_MOBILE
#ifndef SINGLE_WINDOW
	if (window) {
		int x, y, w, h;
		SDL_GetWindowPosition(window, &x, &y);
		SDL_GetWindowSize(window, &w, &h);

		ThemeManager::Instance().Settings().windowX = x;
		ThemeManager::Instance().Settings().windowY = y;
		ThemeManager::Instance().Settings().windowW = w;
		ThemeManager::Instance().Settings().windowH = h;
		ThemeManager::Instance().SaveSettings();
	}
#endif
#endif
	ImGui_ImplSDLRenderer2_Shutdown();
	ImGui_ImplSDL2_Shutdown();
	ImGui::DestroyContext();

	SDL_DestroyRenderer(renderer);
	SDL_DestroyWindow(window);
	SDL_Quit();
#else
	CleanupWebDebuggerGuiWindows();
#endif
}
