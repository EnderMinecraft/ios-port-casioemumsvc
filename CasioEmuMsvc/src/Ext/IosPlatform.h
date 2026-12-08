#pragma once

#include <functional>
#include <string>
#include <vector>

namespace casioemu::ios {
	struct NativeQrSnapshot {
		bool active = false;
		bool complete = false;
		int version = 0;
		std::string data;
		std::string pageData;
	};

	struct NativeLabelItem {
		uint32_t address = 0;
		std::string desc;
	};

	struct NativeHwState {
		float batteryVoltage = 1.5f;
		float solarVoltage = 1.5f;
		bool audioEnable = false;
		bool residualEnabled = true;
		float residualAlpha = 1.0f;
	};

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
		std::function<NativeQrSnapshot()> getQrSnapshot;
		std::function<std::vector<NativeLabelItem>()> getLabels;
		std::function<void(uint32_t addr, bool toMemory)> jumpToAddress;
		std::function<std::string()> getLogs;
		std::function<NativeHwState()> getHwState;
		std::function<void(const NativeHwState&)> setHwState;
	};

	std::string GetDocumentsPath();
	void SyncBundleResources();
	void Vibrate(long milliseconds);
	void GetSafeAreaInsets(float& top, float& bottom, float& left, float& right);
	void ShareFile(const std::string& path);
	bool IsSystemDarkMode();
	std::string GetSystemUIFontPath();
	std::string GetSystemCJKFontPath(const std::string& preference, int* font_no = nullptr);
	void ShowNativeToolPill(const NativeToolMenuCallbacks& callbacks);
	void HideNativeToolPill(bool withSlideTransition = true);
	bool IsIpad();
	float GetIpadSplitRatio();
	void SetIpadSplitRatio(float ratio);
	int GetIpadCalcDockMode();
	void SetIpadCalcDockMode(int mode);
	void UpdateIpadStudioSplitOverlay(bool studioActive);
	void RefreshIpadQuickPill();

	struct NativeOnlineModel {
		std::string id;
		std::string name;
		std::string modelType;
		bool realHardware = false;
	};

	struct NativeOnlineState {
		bool signedIn = false;
		bool busy = false;
		bool authorizing = false;
		bool debugApiKeyEnabled = false;
		std::string debugKeyId;
		std::string debugKeyB64;
		std::string debugServerKeyId;
		std::string debugServerPublicKeyB64;
		std::string apiUrl;
		std::string status;
		std::vector<NativeOnlineModel> models;
	};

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

	struct NativeButtonEntry {
		int x = 0, y = 0, w = 0, h = 0, kiko = 0;
		std::string keyname;
	};

	struct NativeSpriteEntry {
		std::string name;
		int sx = 0, sy = 0, sw = 0, sh = 0;
		int dx = 0, dy = 0, dw = 0, dh = 0;
	};

	struct NativeStatusIndexEntry {
		std::string name;
		int index = 0;
	};

	struct NativeModelAdvancedConfig {
		std::string interfacePath;
		std::string romPath;
		std::string flashPath;
		unsigned short csrMask = 0;
		unsigned char pdValue = 0;
		unsigned short hardwareId = 3;
		unsigned char inkR = 0;
		unsigned char inkG = 0;
		unsigned char inkB = 0;
		bool isBoardModel = false;
		int interfaceWidth = 0;
		int interfaceHeight = 0;
		std::vector<NativeButtonEntry> buttons;
		std::vector<NativeSpriteEntry> sprites;
		std::vector<NativeStatusIndexEntry> statusIndexes;
	};

	struct NativeModelBrowserCallbacks {
		std::function<std::vector<NativeModelEntry>()> getModels;
		std::function<void(const std::string& path)> launchModel;
		std::function<void()> reloadModels;
		std::function<void()> importModel;
		std::function<void()> importFolder;
		std::function<void(const std::string& filePath)> importPackageAtPath;
		std::function<void(const std::string& folderPath)> importFolderAtPath;
		std::function<bool(const std::string& path)> deleteModel;
		std::function<NativeOnlineState()> getOnlineState;
		std::function<void(const std::string& apiUrl)> onlineLogin;
		std::function<void()> onlineLogout;
		std::function<void(const std::string& apiUrl)> onlineRefresh;
		std::function<void(const std::string& modelId)> onlineDownload;
		std::function<void(const std::string& keyId, const std::string& keyB64, const std::string& serverKeyId, const std::string& serverPublicKeyB64)> setDebugOnlineKeys;
		std::function<bool(const std::string& path, const std::string& newName, bool realHw, bool sampleRom, bool newScreen, bool legacyKo, const std::string& clockOverrideHz, std::string& outError)> editModel;
		std::function<bool(const std::string& path, NativeModelAdvancedConfig& outConfig)> getModelAdvancedConfig;
		std::function<bool(const std::string& path, const NativeModelAdvancedConfig& config, std::string& outError)> saveModelAdvancedConfig;
		std::function<bool(const std::string& path, bool useEncryption, const std::string& password, std::string& outFilePath, std::string& outError)> exportModel;
	};

	void ShowNativeModelBrowser(const NativeModelBrowserCallbacks& callbacks);
	void RefreshNativeModelBrowser();
	void RefreshNativeOnlineModels();
	void HideNativeModelBrowser(bool withSlideTransition = false);
	void PromptPassword(const std::string& title, const std::string& message, std::function<void(const std::string& password)> onSubmit);
}
