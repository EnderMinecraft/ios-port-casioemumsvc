#pragma once

#include <functional>
#include <string>
#include <vector>

namespace casioemu::ios {
	struct NativeToolMenuCallbacks {
		std::vector<std::string> toolNames;
		std::function<bool(int)> isToolOpen;
		std::function<void(int)> toggleTool;
		std::function<void()> closeAllTools;
		std::function<void()> returnToMenu;
		std::function<bool()> isPaused;
		std::function<void()> togglePause;
		std::function<void()> resetEmulator;
		std::function<int()> getSpeedMode;
		std::function<void()> cycleSpeedMode;
		std::function<void()> takeScreenshot;
	};

	std::string GetDocumentsPath();
	void SyncBundleResources();
	void Vibrate(long milliseconds);
	void GetSafeAreaInsets(float& top, float& bottom, float& left, float& right);
	void ShareFile(const std::string& path);
	bool IsSystemDarkMode();
	std::string GetSystemUIFontPath();
	std::string GetSystemCJKFontPath(const std::string& preference);
	void ShowNativeToolPill(const NativeToolMenuCallbacks& callbacks);
	void HideNativeToolPill();
}
