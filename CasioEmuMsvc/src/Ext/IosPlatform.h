#pragma once

#include <string>

namespace casioemu::ios {
	std::string GetDocumentsPath();
	void SyncBundleResources();
	void Vibrate(long milliseconds);
}
