#if defined(__APPLE__)
#include <TargetConditionals.h>
#if TARGET_OS_IPHONE

#include "IosPlatform.h"
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

namespace casioemu::ios {

std::string GetDocumentsPath() {
	@autoreleasepool {
		NSArray<NSString*>* paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
		NSString* docs = paths.firstObject ?: NSTemporaryDirectory();
		NSFileManager* fm = [NSFileManager defaultManager];
		[fm createDirectoryAtPath:docs withIntermediateDirectories:YES attributes:nil error:nil];
		return std::string([docs UTF8String]);
	}
}

void SyncBundleResources() {
	@autoreleasepool {
		NSFileManager* fm = [NSFileManager defaultManager];
		NSString* docs = [NSString stringWithUTF8String:GetDocumentsPath().c_str()];
		NSString* bundlePath = [[NSBundle mainBundle] resourcePath];

		NSArray<NSString*>* subdirs = @[@"models", @"screenshots", @"recordings", @"imports", @"exports"];
		for (NSString* dir in subdirs) {
			[fm createDirectoryAtPath:[docs stringByAppendingPathComponent:dir]
			   withIntermediateDirectories:YES
							attributes:nil
								 error:nil];
		}

		if (!bundlePath) {
			return;
		}

		NSString* bundleLocales = [bundlePath stringByAppendingPathComponent:@"locales"];
		NSString* docsLocales = [docs stringByAppendingPathComponent:@"locales"];
		if ([fm fileExistsAtPath:bundleLocales]) {
			[fm createDirectoryAtPath:docsLocales withIntermediateDirectories:YES attributes:nil error:nil];
			NSArray<NSString*>* files = [fm contentsOfDirectoryAtPath:bundleLocales error:nil];
			for (NSString* file in files) {
				NSString* src = [bundleLocales stringByAppendingPathComponent:file];
				NSString* dst = [docsLocales stringByAppendingPathComponent:file];
				if (![fm fileExistsAtPath:dst]) {
					[fm copyItemAtPath:src toPath:dst error:nil];
				}
			}
		}

		NSString* bundleRomsDb = [bundlePath stringByAppendingPathComponent:@"roms.db"];
		NSString* docsRomsDb = [docs stringByAppendingPathComponent:@"roms.db"];
		if ([fm fileExistsAtPath:bundleRomsDb] && ![fm fileExistsAtPath:docsRomsDb]) {
			[fm copyItemAtPath:bundleRomsDb toPath:docsRomsDb error:nil];
		}
	}
}

void Vibrate(long milliseconds) {
	@autoreleasepool {
		UIImpactFeedbackStyle style = UIImpactFeedbackStyleLight;
		if (milliseconds > 40) {
			style = UIImpactFeedbackStyleHeavy;
		} else if (milliseconds > 15) {
			style = UIImpactFeedbackStyleMedium;
		}
		dispatch_async(dispatch_get_main_queue(), ^{
			UIImpactFeedbackGenerator* generator = [[UIImpactFeedbackGenerator alloc] initWithStyle:style];
			[generator prepare];
			[generator impactOccurred];
		});
	}
}


void GetSafeAreaInsets(float& top, float& bottom, float& left, float& right) {
	top = 0.0f;
	bottom = 0.0f;
	left = 0.0f;
	right = 0.0f;
	@autoreleasepool {
		auto readInsets = [&]() {
			UIWindow* keyWindow = nil;
			for (UIScene* scene in [UIApplication sharedApplication].connectedScenes) {
				if (![scene isKindOfClass:[UIWindowScene class]])
					continue;
				UIWindowScene* ws = (UIWindowScene*)scene;
				for (UIWindow* w in ws.windows) {
					if (w.isKeyWindow) {
						keyWindow = w;
						break;
					}
					if (!keyWindow && !w.hidden) {
						keyWindow = w;
					}
				}
				if (keyWindow)
					break;
			}
			if (keyWindow) {
				UIEdgeInsets insets = keyWindow.safeAreaInsets;
				top = static_cast<float>(insets.top);
				bottom = static_cast<float>(insets.bottom);
				left = static_cast<float>(insets.left);
				right = static_cast<float>(insets.right);
			}
		};
		if ([NSThread isMainThread]) {
			readInsets();
		} else {
			dispatch_sync(dispatch_get_main_queue(), ^{
				readInsets();
			});
		}
	}
}


void ShareFile(const std::string& path) {
	@autoreleasepool {
		NSString* nsPath = [NSString stringWithUTF8String:path.c_str()];
		if (!nsPath || ![[NSFileManager defaultManager] fileExistsAtPath:nsPath]) {
			return;
		}
		NSURL* fileUrl = [NSURL fileURLWithPath:nsPath];
		dispatch_async(dispatch_get_main_queue(), ^{
			UIViewController* rootVC = nil;
			for (UIScene* scene in [UIApplication sharedApplication].connectedScenes) {
				if (![scene isKindOfClass:[UIWindowScene class]])
					continue;
				UIWindowScene* ws = (UIWindowScene*)scene;
				for (UIWindow* w in ws.windows) {
					if (w.isKeyWindow && w.rootViewController) {
						rootVC = w.rootViewController;
						break;
					}
					if (!rootVC && !w.hidden && w.rootViewController) {
						rootVC = w.rootViewController;
					}
				}
				if (rootVC)
					break;
			}
			if (!rootVC)
				return;
			while (rootVC.presentedViewController) {
				rootVC = rootVC.presentedViewController;
			}
			UIActivityViewController* avc = [[UIActivityViewController alloc] initWithActivityItems:@[fileUrl] applicationActivities:nil];
			if (avc.popoverPresentationController) {
				avc.popoverPresentationController.sourceView = rootVC.view;
				avc.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(rootVC.view.bounds), CGRectGetMidY(rootVC.view.bounds), 1, 1);
				avc.popoverPresentationController.permittedArrowDirections = 0;
			}
			[rootVC presentViewController:avc animated:YES completion:nil];
		});
	}
}

} // namespace casioemu::ios

#endif // TARGET_OS_IPHONE
#endif // __APPLE__
