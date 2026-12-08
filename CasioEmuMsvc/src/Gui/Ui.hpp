#pragma once
#include "Chipset/MMU.hpp"
#include "Emulator.hpp"
#include "LabelFile.h"
#include "ThemeManager.h"
#include <algorithm>
#include <cmath>
#ifdef CASIOEMU_IOS
#include "Ext/IosPlatform.h"
#endif
#include "imgui/imgui.h"
#include "imgui/imgui_internal.h"


class CodeViewer;
class SnapshotWindow;
CodeViewer* test_gui(bool* guiCreated, SDL_Window*, SDL_Renderer*);
void gui_cleanup();
void gui_cleanup_session();
void gui_loop();
extern char* n_ram_buffer;
extern int top_bar_size;
bool IsPointInOverlayPill(float x, float y);
bool HasOpenDebugWindow();
extern casioemu::MMU* me_mmu;
extern casioemu::Emulator* m_emu;
extern SDL_Window* window;
extern SDL_Renderer* renderer;
extern std::vector<Label> g_labels;
extern uint32_t pc_cache;
extern CodeViewer* code_viewer;
extern SnapshotWindow* snapshot_window;
extern std::vector<class UIWindow*> windows;
extern class UIWindow* g_activeStudioTab;

void SetDebugbreak(void); 
class UIWindow {
public:
	UIWindow(const char* name) : name(name) {
#ifdef CASIOEMU_MOBILE
		inital_size = ImVec2(
			800 * ThemeManager::Instance().fontScale,
			800 * ThemeManager::Instance().fontScale);
#else
		inital_size = ImVec2(800, 800);
#endif
	}
	const char* name{};
	bool open = true;
	bool bring_to_front_requested = false;
	bool has_layout_orientation = false;
	bool last_is_landscape = false;
	float last_ipad_split_ratio = -1.0f;
	ImVec2 inital_size;
	ImGuiWindowFlags flags{};

	virtual void Render() {
		if (!open)
			return;
#ifdef CASIOEMU_MOBILE
		ImGui::PushStyleVar(ImGuiStyleVar_WindowPadding,
			ImVec2(ThemeManager::Instance().padding, ThemeManager::Instance().padding));
#endif
		if (bring_to_front_requested) {
			ImGui::SetNextWindowFocus();
			bring_to_front_requested = false;
		}
		ImGuiWindowFlags effFlags = flags;
#ifdef CASIOEMU_IOS
		const bool studioDocked = !ThemeManager::Instance().Settings().useClassicUi;
		{
			const ImVec2 disp = ImGui::GetIO().DisplaySize;
			float iosTop = 0.0f, iosBottom = 0.0f, iosLeft = 0.0f, iosRight = 0.0f;
			casioemu::ios::GetSafeAreaInsets(iosTop, iosBottom, iosLeft, iosRight);
			const float baseMinY = std::max(static_cast<float>(top_bar_size) + 4.0f, iosTop + (studioDocked ? 46.0f : 8.0f));
			const float tabBarH = studioDocked ? (ImGui::GetFrameHeight() + 10.0f) : 0.0f;
			const float minY = baseMinY + tabBarH;
			const bool isLandscape = disp.x > disp.y;
			const float safeW = std::max(240.0f, disp.x - iosLeft - iosRight);
			const bool isIpad = casioemu::ios::IsIpad();
			const float splitRatio = isIpad ? casioemu::ios::GetIpadSplitRatio() : 0.36f;
			const float posX = isLandscape ? (iosLeft + safeW * splitRatio + (isIpad ? 12.0f : 8.0f)) : (iosLeft + 8.0f);
			const float maxW = std::max(240.0f, disp.x - iosRight - posX - 8.0f);
			const float maxH = std::max(200.0f, disp.y - minY - iosBottom - 8.0f);
			if (studioDocked) {
				ImGui::SetNextWindowSize(ImVec2(maxW, maxH), ImGuiCond_Always);
				ImGui::SetNextWindowPos(ImVec2(posX, minY), ImGuiCond_Always);
				effFlags |= ImGuiWindowFlags_NoTitleBar | ImGuiWindowFlags_NoMove | ImGuiWindowFlags_NoResize | ImGuiWindowFlags_NoCollapse;
			} else {
				const ImVec2 clampedSize(
					isLandscape ? maxW : std::min(inital_size.x, maxW),
					isLandscape ? maxH : std::min(inital_size.y, maxH));
				const bool splitChanged = isIpad && isLandscape && (std::abs(last_ipad_split_ratio - splitRatio) > 0.002f);
				const ImGuiCond cond = (!has_layout_orientation || last_is_landscape != isLandscape || splitChanged)
					? ImGuiCond_Always : ImGuiCond_FirstUseEver;
				has_layout_orientation = true;
				last_is_landscape = isLandscape;
				last_ipad_split_ratio = splitRatio;
				ImGui::SetNextWindowSize(clampedSize, cond);
				ImGui::SetNextWindowPos(ImVec2(posX, minY), cond);
				ImGui::SetNextWindowSizeConstraints(ImVec2(200.0f, 160.0f), ImVec2(FLT_MAX, FLT_MAX));
			}
		}
#else
		ImGui::SetNextWindowSize(inital_size, ImGuiCond_FirstUseEver);
#endif
#ifdef CASIOEMU_CORE_WEB
		if (ImGui::Begin(name, nullptr, effFlags)) {
#else
		if (ImGui::Begin(name, &open, effFlags)) {
#endif
			RenderCore();
		}
		ImGui::End();

#ifdef CASIOEMU_MOBILE
		ImGui::PopStyleVar();
#endif
	}
	void BringToFront() {
		open = true;
		bring_to_front_requested = true;
		g_activeStudioTab = this;
	}
	virtual void RenderCore() = 0;
	// Optional: navigate the window to a specific memory address. No-op by default.
	virtual void GotoMemoryAddress(uint32_t /*addr*/) {}
	virtual ~UIWindow() {}


};

// protected:
//	// syntax: prompt_if_error(func)(...);
//	auto prompt_if_error(auto f) {
//	}

namespace UIHelpers {
	// Button with keyboard shortcut tooltip
	inline bool ButtonWithShortcut(const char* label, const char* shortcut, ImVec2 size = { 0, 0 }) {
		bool pressed = ImGui::Button(label, size);
		if (shortcut && ImGui::IsItemHovered(ImGuiHoveredFlags_DelayShort)) {
			ImGui::BeginTooltip();
			ImGui::TextDisabled("Shortcut: %s", shortcut);
			ImGui::EndTooltip();
		}
		return pressed;
	}

	// (?) Help marker - displays a tooltip on hover
	inline void HelpMarker(const char* desc) {
		ImGui::TextDisabled("(?)");
		if (ImGui::IsItemHovered(ImGuiHoveredFlags_DelayShort)) {
			ImGui::BeginTooltip();
			ImGui::PushTextWrapPos(ImGui::GetFontSize() * 25.0f);
			ImGui::TextUnformatted(desc);
			ImGui::PopTextWrapPos();
			ImGui::EndTooltip();
		}
	}

	// Group/Section header with separator line
	inline void SectionHeader(const char* label) {
		ImGui::Spacing();
		ImGui::TextUnformatted(label);
		ImGui::Separator();
		ImGui::Spacing();
	}

	// Colored status badge
	inline void StatusBadge(const char* text, const ImVec4& color) {
		ImGui::PushStyleColor(ImGuiCol_Button, color);
		ImGui::PushStyleColor(ImGuiCol_ButtonHovered, color);
		ImGui::PushStyleColor(ImGuiCol_ButtonActive, color);
		ImGui::SmallButton(text);
		ImGui::PopStyleColor(3);
	}

	// Color constants (proper 0.0 - 1.0 range)
	inline constexpr ImVec4 kColorSuccess = ImVec4(0.30f, 0.80f, 0.30f, 1.0f);
	inline constexpr ImVec4 kColorWarning = ImVec4(0.95f, 0.80f, 0.20f, 1.0f);
	inline constexpr ImVec4 kColorError   = ImVec4(0.95f, 0.30f, 0.30f, 1.0f);
	inline constexpr ImVec4 kColorInfo    = ImVec4(0.40f, 0.60f, 0.90f, 1.0f);
	inline constexpr ImVec4 kColorMuted   = ImVec4(0.55f, 0.55f, 0.60f, 1.0f);

	// Jump target types: code address navigates the Code Viewer disassembler,
	// memory address navigates the RAM/ROM hex editor.
	enum class JumpTarget { Code, Memory, Both };

	// Clickable address link (implemented in Ui.cpp).
	// - Left-click: jumps according to `defaultTarget`
	// - Right-click: opens a context menu offering both Code Jump and Memory Jump
	void ClickableAddress(uint32_t addr, JumpTarget defaultTarget = JumpTarget::Code);

	// Programmatically navigate the memory editor to `addr`.
	void JumpToMemory(uint32_t addr);
}

inline constexpr ImGuiTableFlags pretty_table = ImGuiTableFlags_RowBg | ImGuiTableFlags_BordersOuter | ImGuiTableFlags_BordersV | ImGuiTableFlags_Reorderable | ImGuiTableFlags_Resizable;
