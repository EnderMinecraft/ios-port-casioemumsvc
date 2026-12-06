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

	struct NativeModelEntry {
		std::string path;
		std::string name;
		std::string version;
		std::string type;
		std::string id;
		std::string checksum;
		std::string interfaceImagePath;
		std::string clockOverrideHz;
		bool realhw = false;
		bool isRecent = false;
		bool isSampleRom = false;
		bool enableNewScreen = false;
		bool legacyKo = false;
	};

	struct NativeModelBrowserCallbacks {
		std::function<std::vector<NativeModelEntry>()> getModels;
		std::function<void(const std::string& path)> launchModel;
		std::function<void()> reloadModels;
		std::function<void()> importModel;
		std::function<bool(const std::string& path)> deleteModel;
		std::function<void()> openOnlineMode;
		std::function<bool(const std::string& path, const std::string& newName, bool realHw, bool sampleRom, bool newScreen, bool legacyKo, const std::string& clockOverrideHz, std::string& outError)> editModel;
		std::function<bool(const std::string& path, bool useEncryption, const std::string& password, std::string& outFilePath, std::string& outError)> exportModel;
	};

	void ShowNativeModelBrowser(const NativeModelBrowserCallbacks& callbacks);
	void RefreshNativeModelBrowser();
	void HideNativeModelBrowser(bool withSlideTransition = false);
	void PromptPassword(const std::string& title, const std::string& message, std::function<void(const std::string& password)> onSubmit);
}
