#pragma once

#include <string>

namespace casioemu::ios {
	std::string GetDocumentsPath();
	void SyncBundleResources();
	void Vibrate(long milliseconds);
	void GetSafeAreaInsets(float& top, float& bottom, float& left, float& right);
	void ShareFile(const std::string& path);
}
