#if defined(__APPLE__)
#include <TargetConditionals.h>
#if TARGET_OS_IPHONE

#include "IosPlatform.h"
#include "Localization.h"
#include "ThemeManager.h"
#include "vibration.h"
#include <filesystem>
#include <fstream>
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreText/CoreText.h>
#import <CoreImage/CoreImage.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <atomic>
#include <cmath>
#include <mutex>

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


static UIWindow* FindKeyUIWindow();
static void SetUseIpadUi(bool enabled);

bool IsSystemDarkMode() {
	@autoreleasepool {
		if (@available(iOS 13.0, *)) {
			UIWindow* keyWindow = FindKeyUIWindow();
			if (keyWindow) {
				return keyWindow.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
			}
			return [UITraitCollection currentTraitCollection].userInterfaceStyle == UIUserInterfaceStyleDark;
		}
		return false;
	}
}

static bool FontFileHasTrueTypeGlyf(NSString* path) {
	NSURL* url = [NSURL fileURLWithPath:path];
	CFArrayRef descs = CTFontManagerCreateFontDescriptorsFromURL((__bridge CFURLRef)url);
	if (!descs) return false;
	bool hasGlyf = false;
	if (CFArrayGetCount(descs) > 0) {
		CTFontDescriptorRef desc = (CTFontDescriptorRef)CFArrayGetValueAtIndex(descs, 0);
		CTFontRef font = CTFontCreateWithFontDescriptor(desc, 15.0, NULL);
		if (font) {
			CFDataRef glyf = CTFontCopyTable(font, kCTFontTableGlyf, kCTFontTableOptionNoOptions);
			if (glyf) {
				hasGlyf = (CFDataGetLength(glyf) > 0);
				CFRelease(glyf);
			}
			CFRelease(font);
		}
	}
	CFRelease(descs);
	return hasGlyf;
}

std::string GetSystemUIFontPath() {
	@autoreleasepool {
		NSArray<NSString*>* candidates = @[
			@"/System/Library/Fonts/Core/SFUI.ttf",
			@"/System/Library/Fonts/CoreUI/SFUIRegular.ttf",
			@"/System/Library/Fonts/Core/SFNS.ttf",
			@"/System/Library/Fonts/Core/HelveticaNeue.ttc",
			@"/System/Library/Fonts/Core/Helvetica.ttc",
			@"/System/Library/Fonts/CoreAddition/Arial.ttf",
			@"/System/Library/Fonts/LanguageSupport/PingFang.ttc"
		];
		NSFileManager* fm = [NSFileManager defaultManager];
		for (NSString* path in candidates) {
			if ([fm isReadableFileAtPath:path] && FontFileHasTrueTypeGlyf(path)) {
				return std::string([path UTF8String]);
			}
		}
		return "";
	}
}


std::string GetSystemCJKFontPath(const std::string& preference, int* font_no) {
	if (font_no) *font_no = 0;
	@autoreleasepool {
		CFStringRef sample = CFSTR("中文测试");
		if (preference == "JP") {
			sample = CFSTR("日本語あいうえお");
		} else if (preference == "KR") {
			sample = CFSTR("한국어테스트");
		}
		CTFontRef baseFont = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, 15.0, NULL);
		if (baseFont) {
			CTFontRef fallbackFont = CTFontCreateForString(baseFont, sample, CFRangeMake(0, CFStringGetLength(sample)));
			if (fallbackFont) {
				CFURLRef url = (CFURLRef)CTFontCopyAttribute(fallbackFont, kCTFontURLAttribute);
				if (url) {
					NSString* path = [(__bridge NSURL*)url path];
					if (path && [[NSFileManager defaultManager] isReadableFileAtPath:path]) {
						if (font_no) {
							CFStringRef psName = CTFontCopyPostScriptName(fallbackFont);
							CFArrayRef descs = CTFontManagerCreateFontDescriptorsFromURL(url);
							if (psName && descs) {
								CFIndex count = CFArrayGetCount(descs);
								for (CFIndex i = 0; i < count; ++i) {
									CTFontDescriptorRef d = (CTFontDescriptorRef)CFArrayGetValueAtIndex(descs, i);
									CFStringRef dPs = (CFStringRef)CTFontDescriptorCopyAttribute(d, kCTFontNameAttribute);
									BOOL match = (dPs && CFStringCompare(psName, dPs, 0) == kCFCompareEqualTo);
									if (dPs) CFRelease(dPs);
									if (match) { *font_no = static_cast<int>(i); break; }
								}
							}
							if (descs) CFRelease(descs);
							if (psName) CFRelease(psName);
						}
						CFRelease(url);
						CFRelease(fallbackFont);
						CFRelease(baseFont);
						return std::string([path UTF8String]);
					}
					CFRelease(url);
				}
				CFRelease(fallbackFont);
			}
			CFRelease(baseFont);
		}
		return "";
	}
}

static UIVisualEffectView* g_nativeToolPillContainer = nil;
static UIVisualEffectView* g_nativeMenuPillContainer = nil;
static NativeToolMenuCallbacks g_toolCallbacks;
static casioemu::ios::NativeModelBrowserCallbacks g_browserCallbacks;
static UINavigationController* g_browserNavController = nil;
static UIViewController* g_ipadBrowserHostController = nil;
static UISplitViewController* g_ipadBrowserSplitController = nil;
static UINavigationController* g_onlineNavController = nil;
static UIVisualEffectView* g_ipadQuickPillContainer = nil;
static UIButton* g_ipadPauseButton = nil;
static UIButton* g_ipadDockButton = nil;
static UIButton* g_ipadSpeedButton = nil;
static UIView* g_ipadSplitDivider = nil;
static std::atomic<float> g_ipadSplitRatio{0.38f};
static std::atomic<int> g_ipadCalcDockMode{0};
static std::atomic<bool> g_useIpadUi{false};
static std::once_flag g_ipadPrefsOnce;
static std::atomic<bool> g_lastIpadStudioActive{false};
static std::atomic<bool> g_ipadDividerDragging{false};

static void EnsureIpadPrefsLoaded() {
	std::call_once(g_ipadPrefsOnce, []() {
		NSUserDefaults* defs = [NSUserDefaults standardUserDefaults];
		const bool nativeIpad = ([UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPad);
		if ([defs objectForKey:@"CasioUseIpadUI"]) {
			g_useIpadUi.store([defs boolForKey:@"CasioUseIpadUI"], std::memory_order_relaxed);
		} else {
			g_useIpadUi.store(nativeIpad, std::memory_order_relaxed);
		}
		if ([defs objectForKey:@"CasioIpadSplitRatio"]) {
			float r = [defs floatForKey:@"CasioIpadSplitRatio"];
			g_ipadSplitRatio.store((r <= 0.05f) ? 0.0f : std::clamp(r, 0.25f, 0.60f), std::memory_order_relaxed);
		}
		if ([defs objectForKey:@"CasioIpadCalcDockMode"]) {
			int m = static_cast<int>([defs integerForKey:@"CasioIpadCalcDockMode"]);
			g_ipadCalcDockMode.store((m >= 0 && m <= 2) ? m : 0, std::memory_order_relaxed);
		}
	});
}

static UIWindow* g_transitionOverlayWindow = nil;
static BOOL g_transitionSlideLeft = YES;

static UIWindow* FindKeyUIWindow();

static void FinishScreenTransitionOverlay() {
	if (!g_transitionOverlayWindow || g_transitionOverlayWindow.hidden) return;
	CGFloat w = g_transitionOverlayWindow.bounds.size.width;
	if (w <= 0.0) w = [UIScreen mainScreen].bounds.size.width;
	CGFloat tx = g_transitionSlideLeft ? -w : w;
	[UIView animateWithDuration:0.28 delay:0.02 options:UIViewAnimationOptionCurveEaseInOut animations:^{
		g_transitionOverlayWindow.transform = CGAffineTransformMakeTranslation(tx, 0.0);
	} completion:^(BOOL finished) {
		g_transitionOverlayWindow.hidden = YES;
		g_transitionOverlayWindow.transform = CGAffineTransformIdentity;
		for (UIView* sub in [g_transitionOverlayWindow.subviews copy]) {
			[sub removeFromSuperview];
		}
	}];
}

static void BeginScreenTransitionOverlay(BOOL slideLeft) {
	UIWindow* keyWindow = FindKeyUIWindow();
	if (!keyWindow || !keyWindow.windowScene) return;
	g_transitionSlideLeft = slideLeft;
	if (!g_transitionOverlayWindow) {
		g_transitionOverlayWindow = [[UIWindow alloc] initWithWindowScene:keyWindow.windowScene];
		g_transitionOverlayWindow.windowLevel = UIWindowLevelAlert - 1.0;
		g_transitionOverlayWindow.userInteractionEnabled = NO;
		g_transitionOverlayWindow.backgroundColor = [UIColor systemBackgroundColor];
	}
	g_transitionOverlayWindow.transform = CGAffineTransformIdentity;
	UIView* snap = [keyWindow snapshotViewAfterScreenUpdates:NO];
	for (UIView* sub in [g_transitionOverlayWindow.subviews copy]) {
		[sub removeFromSuperview];
	}
	if (snap) {
		snap.frame = g_transitionOverlayWindow.bounds;
		snap.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
		[g_transitionOverlayWindow addSubview:snap];
	}
	g_transitionOverlayWindow.alpha = 1.0;
	g_transitionOverlayWindow.hidden = NO;

	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
		if (g_transitionOverlayWindow && !g_transitionOverlayWindow.hidden) {
			FinishScreenTransitionOverlay();
		}
	});
}

static UIWindow* FindKeyUIWindow() {
	for (UIScene* scene in [UIApplication sharedApplication].connectedScenes) {
		if (![scene isKindOfClass:[UIWindowScene class]])
			continue;
		UIWindowScene* ws = (UIWindowScene*)scene;
		for (UIWindow* w in ws.windows) {
			if (w.isKeyWindow)
				return w;
		}
		for (UIWindow* w in ws.windows) {
			if (!w.hidden)
				return w;
		}
	}
	return nil;
}

} // namespace casioemu::ios

static UIImage* SafeSystemImage(NSString* primary, NSString* fallback) {
	UIImage* img = [UIImage systemImageNamed:primary];
	if (!img && fallback) {
		img = [UIImage systemImageNamed:fallback];
	}
	return img;
}

static UIButton* MakeNativeDropdownButton(NSString* title) {
	UIButton* btn = [UIButton buttonWithType:UIButtonTypeSystem];
	UIImageSymbolConfiguration* cfg = [UIImageSymbolConfiguration configurationWithPointSize:12.0 weight:UIImageSymbolWeightSemibold];
	UIImage* chev = [UIImage systemImageNamed:@"chevron.up.chevron.down" withConfiguration:cfg];
	if (@available(iOS 15.0, *)) {
		UIButtonConfiguration* bcfg = [UIButtonConfiguration plainButtonConfiguration];
		bcfg.title = title;
		bcfg.image = chev;
		bcfg.imagePlacement = NSDirectionalRectEdgeTrailing;
		bcfg.imagePadding = 5.0;
		bcfg.contentInsets = NSDirectionalEdgeInsetsMake(4.0, 6.0, 4.0, 2.0);
		btn.configuration = bcfg;
	} else {
		[btn setTitle:title forState:UIControlStateNormal];
		[btn setImage:chev forState:UIControlStateNormal];
		btn.semanticContentAttribute = UISemanticContentAttributeForceRightToLeft;
		btn.titleLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightMedium];
	}
	[btn sizeToFit];
	return btn;
}

static NSString* LocalizedSheetString(
    const char* key,
    const char* en,
    const char* vi,
    const char* zh,
    const char* ja,
    const char* ko,
    const char* ru,
    const char* fr,
    const char* de,
    const char* es) {
	if (key && key[0] != '\0') {
		std::string val = g_local.Get(key);
		if (!val.empty() && val != key) {
			return [NSString stringWithUTF8String:val.c_str()] ?: [NSString stringWithUTF8String:en];
		}
	}
	std::string lang = g_local.GetCurrentLanguage();
	const char* chosen = en;
	if (lang.rfind("vi", 0) == 0) chosen = vi;
	else if (lang.rfind("zh", 0) == 0) chosen = zh;
	else if (lang.rfind("ja", 0) == 0) chosen = ja;
	else if (lang.rfind("ko", 0) == 0) chosen = ko;
	else if (lang.rfind("ru", 0) == 0) chosen = ru;
	else if (lang.rfind("fr", 0) == 0) chosen = fr;
	else if (lang.rfind("de", 0) == 0) chosen = de;
	else if (lang.rfind("es", 0) == 0) chosen = es;
	return [NSString stringWithUTF8String:chosen] ?: @"";
}

@interface CasioNativeQrViewController : UIViewController
@end

@implementation CasioNativeQrViewController {
	UIImageView* _qrImageView;
	UILabel* _statusLabel;
	UITextView* _payloadView;
	std::string _payload;
}

- (void)viewDidLoad {
	[super viewDidLoad];
	self.title = @"QR Code";
	self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
	self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(onDone)];

	_statusLabel = [[UILabel alloc] init];
	_statusLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];
	_statusLabel.textColor = [UIColor secondaryLabelColor];
	_statusLabel.textAlignment = NSTextAlignmentCenter;
	_statusLabel.numberOfLines = 2;

	_qrImageView = [[UIImageView alloc] init];
	_qrImageView.contentMode = UIViewContentModeScaleAspectFit;
	_qrImageView.backgroundColor = [UIColor whiteColor];
	_qrImageView.layer.cornerRadius = 12.0;
	_qrImageView.clipsToBounds = YES;
	_qrImageView.layer.magnificationFilter = kCAFilterNearest;

	_payloadView = [[UITextView alloc] init];
	_payloadView.editable = NO;
	_payloadView.font = [UIFont monospacedSystemFontOfSize:13.0 weight:UIFontWeightRegular];
	_payloadView.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
	_payloadView.layer.cornerRadius = 10.0;

	UIButton* copyBtn = [UIButton buttonWithType:UIButtonTypeSystem];
	[copyBtn setTitle:@"Copy" forState:UIControlStateNormal];
	[copyBtn addTarget:self action:@selector(onCopy) forControlEvents:UIControlEventTouchUpInside];

	UIButton* shareBtn = [UIButton buttonWithType:UIButtonTypeSystem];
	[shareBtn setTitle:@"Share / Open" forState:UIControlStateNormal];
	[shareBtn addTarget:self action:@selector(onShare) forControlEvents:UIControlEventTouchUpInside];

	UIStackView* btnRow = [[UIStackView alloc] initWithArrangedSubviews:@[copyBtn, shareBtn]];
	btnRow.axis = UILayoutConstraintAxisHorizontal;
	btnRow.distribution = UIStackViewDistributionFillEqually;
	btnRow.spacing = 12.0;

	UIStackView* stack = [[UIStackView alloc] initWithArrangedSubviews:@[_statusLabel, _qrImageView, _payloadView, btnRow]];
	stack.axis = UILayoutConstraintAxisVertical;
	stack.spacing = 12.0;
	stack.translatesAutoresizingMaskIntoConstraints = NO;
	[self.view addSubview:stack];

	UILayoutGuide* safe = self.view.safeAreaLayoutGuide;
	[NSLayoutConstraint activateConstraints:@[
		[stack.topAnchor constraintEqualToAnchor:safe.topAnchor constant:16.0],
		[stack.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-16.0],
		[stack.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16.0],
		[stack.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16.0],
		[_qrImageView.heightAnchor constraintEqualToConstant:200.0],
		[_payloadView.heightAnchor constraintGreaterThanOrEqualToConstant:90.0]
	]];
	[self refreshQr];
}

- (void)refreshQr {
	casioemu::ios::NativeQrSnapshot qr;
	if (casioemu::ios::g_toolCallbacks.getQrSnapshot) {
		qr = casioemu::ios::g_toolCallbacks.getQrSnapshot();
	}
	_payload = qr.complete ? qr.data : qr.pageData;
	_statusLabel.text = [NSString stringWithFormat:@"Status: %@ • Version: %d • Length: %zu",
	    qr.active ? @"Active" : @"Inactive", qr.version, _payload.size()];
	NSString* text = [NSString stringWithUTF8String:_payload.c_str()] ?: @"";
	_payloadView.text = text.length > 0 ? text : @"No QR payload captured yet.";
	if (text.length > 0) {
		Class ciFilterCls = NSClassFromString(@"CIFilter");
		CIFilter* filter = ciFilterCls ? [ciFilterCls filterWithName:@"CIQRCodeGenerator"] : nil;
		[filter setValue:[text dataUsingEncoding:NSUTF8StringEncoding] forKey:@"inputMessage"];
		[filter setValue:@"M" forKey:@"inputCorrectionLevel"];
		CIImage* ci = filter.outputImage;
		if (ci) {
			CIImage* scaled = [ci imageByApplyingTransform:CGAffineTransformMakeScale(8.0, 8.0)];
			_qrImageView.image = [UIImage imageWithCIImage:scaled];
		}
	} else {
		_qrImageView.image = nil;
	}
}

- (void)onCopy {
	if (!_payload.empty()) {
		[UIPasteboard generalPasteboard].string = [NSString stringWithUTF8String:_payload.c_str()] ?: @"";
	}
}

- (void)onShare {
	if (_payload.empty()) return;
	NSString* text = [NSString stringWithUTF8String:_payload.c_str()] ?: @"";
	NSURL* url = [NSURL URLWithString:text];
	id item = (url && ([[url.scheme lowercaseString] isEqualToString:@"http"] || [[url.scheme lowercaseString] isEqualToString:@"https"])) ? url : text;
	UIActivityViewController* avc = [[UIActivityViewController alloc] initWithActivityItems:@[item] applicationActivities:nil];
	if (avc.popoverPresentationController) {
		avc.popoverPresentationController.sourceView = self.view;
		avc.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 1, 1);
	}
	[self presentViewController:avc animated:YES completion:nil];
}

- (void)onDone { [self dismissViewControllerAnimated:YES completion:nil]; }
@end

@interface CasioNativeLabelsViewController : UITableViewController <UISearchResultsUpdating>
@end

@implementation CasioNativeLabelsViewController {
	std::vector<casioemu::ios::NativeLabelItem> _all;
	std::vector<casioemu::ios::NativeLabelItem> _filtered;
	UISearchController* _search;
}

- (instancetype)init { return [super initWithStyle:UITableViewStyleInsetGrouped]; }

- (void)viewDidLoad {
	[super viewDidLoad];
	self.title = @"Labels";
	self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(onDone)];
	_search = [[UISearchController alloc] initWithSearchResultsController:nil];
	_search.searchResultsUpdater = self;
	_search.obscuresBackgroundDuringPresentation = NO;
	self.navigationItem.searchController = _search;
	self.navigationItem.hidesSearchBarWhenScrolling = NO;
	self.definesPresentationContext = YES;
	if (casioemu::ios::g_toolCallbacks.getLabels) {
		_all = casioemu::ios::g_toolCallbacks.getLabels();
	}
	[self applyFilter];
}

- (void)applyFilter {
	_filtered.clear();
	NSString* q = [_search.searchBar.text lowercaseString] ?: @"";
	for (const auto& lb : _all) {
		if (q.length > 0) {
			NSString* hay = [[NSString stringWithFormat:@"0x%X %s", lb.address, lb.desc.c_str()] lowercaseString];
			if (![hay containsString:q]) continue;
		}
		_filtered.push_back(lb);
	}
	[self.tableView reloadData];
}

- (void)updateSearchResultsForSearchController:(UISearchController*)sc { [self applyFilter]; }

- (NSInteger)tableView:(UITableView*)tv numberOfRowsInSection:(NSInteger)section { return static_cast<NSInteger>(_filtered.size()); }

- (UITableViewCell*)tableView:(UITableView*)tv cellForRowAtIndexPath:(NSIndexPath*)indexPath {
	UITableViewCell* cell = [tv dequeueReusableCellWithIdentifier:@"LblCell"];
	if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"LblCell"];
	const auto& lb = _filtered[indexPath.row];
	cell.textLabel.text = [NSString stringWithUTF8String:lb.desc.c_str()] ?: @"Label";
	cell.detailTextLabel.text = [NSString stringWithFormat:@"0x%X", lb.address];
	cell.detailTextLabel.font = [UIFont monospacedSystemFontOfSize:13.0 weight:UIFontWeightSemibold];
	return cell;
}

- (void)tableView:(UITableView*)tv didSelectRowAtIndexPath:(NSIndexPath*)indexPath {
	[tv deselectRowAtIndexPath:indexPath animated:YES];
	uint32_t addr = _filtered[indexPath.row].address;
	UIAlertController* ac = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"0x%X", addr] message:nil preferredStyle:UIAlertControllerStyleActionSheet];
	[ac addAction:[UIAlertAction actionWithTitle:@"Jump in CodeViewer" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) {
		[self dismissViewControllerAnimated:YES completion:^{
			if (casioemu::ios::g_toolCallbacks.jumpToAddress) casioemu::ios::g_toolCallbacks.jumpToAddress(addr, false);
		}];
	}]];
	[ac addAction:[UIAlertAction actionWithTitle:@"Jump in Memory" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) {
		[self dismissViewControllerAnimated:YES completion:^{
			if (casioemu::ios::g_toolCallbacks.jumpToAddress) casioemu::ios::g_toolCallbacks.jumpToAddress(addr, true);
		}];
	}]];
	[ac addAction:[UIAlertAction actionWithTitle:@"Copy Address" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) {
		[UIPasteboard generalPasteboard].string = [NSString stringWithFormat:@"%X", addr];
	}]];
	[ac addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
	if (ac.popoverPresentationController) {
		UITableViewCell* cell = [tv cellForRowAtIndexPath:indexPath];
		ac.popoverPresentationController.sourceView = cell ?: self.view;
		ac.popoverPresentationController.sourceRect = cell ? cell.bounds : self.view.bounds;
	}
	[self presentViewController:ac animated:YES completion:nil];
}

- (void)onDone { [self dismissViewControllerAnimated:YES completion:nil]; }
@end

@interface CasioNativeLogsViewController : UIViewController
@end

@implementation CasioNativeLogsViewController {
	UITextView* _textView;
}

- (void)viewDidLoad {
	[super viewDidLoad];
	self.title = @"Logs";
	self.view.backgroundColor = [UIColor systemBackgroundColor];
	self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAction target:self action:@selector(onShare)];
	self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(onDone)];

	_textView = [[UITextView alloc] init];
	_textView.editable = NO;
	_textView.font = [UIFont monospacedSystemFontOfSize:12.0 weight:UIFontWeightRegular];
	_textView.translatesAutoresizingMaskIntoConstraints = NO;
	std::string logs = casioemu::ios::g_toolCallbacks.getLogs ? casioemu::ios::g_toolCallbacks.getLogs() : "";
	NSString* ns = [NSString stringWithUTF8String:logs.c_str()] ?: @"";
	_textView.text = ns.length > 0 ? ns : @"No logs recorded.";
	[self.view addSubview:_textView];
	UILayoutGuide* safe = self.view.safeAreaLayoutGuide;
	[NSLayoutConstraint activateConstraints:@[
		[_textView.topAnchor constraintEqualToAnchor:safe.topAnchor],
		[_textView.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
		[_textView.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
		[_textView.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor]
	]];
}

- (void)onShare {
	UIActivityViewController* avc = [[UIActivityViewController alloc] initWithActivityItems:@[_textView.text ?: @""] applicationActivities:nil];
	if (avc.popoverPresentationController) {
		avc.popoverPresentationController.barButtonItem = self.navigationItem.leftBarButtonItem;
	}
	[self presentViewController:avc animated:YES completion:nil];
}

- (void)onDone { [self dismissViewControllerAnimated:YES completion:nil]; }
@end

@interface CasioNativeHwViewController : UITableViewController
@end

@implementation CasioNativeHwViewController {
	casioemu::ios::NativeHwState _st;
	UISlider* _batSlider;
	UILabel* _batLabel;
	UISlider* _solSlider;
	UILabel* _solLabel;
	UISwitch* _audioSwitch;
	UISwitch* _resSwitch;
	UISlider* _resAlphaSlider;
	UILabel* _resAlphaLabel;
}

- (instancetype)init { return [super initWithStyle:UITableViewStyleInsetGrouped]; }

- (void)viewDidLoad {
	[super viewDidLoad];
	self.title = @"Hardware";
	self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(onDone)];
	if (casioemu::ios::g_toolCallbacks.getHwState) {
		_st = casioemu::ios::g_toolCallbacks.getHwState();
	}
	_batSlider = [[UISlider alloc] init]; _batSlider.minimumValue = 0.0f; _batSlider.maximumValue = 3.0f; _batSlider.value = _st.batteryVoltage;
	[_batSlider addTarget:self action:@selector(onChanged) forControlEvents:UIControlEventValueChanged];
	_batLabel = [[UILabel alloc] init]; _batLabel.font = [UIFont monospacedSystemFontOfSize:13.0 weight:UIFontWeightSemibold];
	_batLabel.text = [NSString stringWithFormat:@"%.2fV", _st.batteryVoltage];

	_solSlider = [[UISlider alloc] init]; _solSlider.minimumValue = 0.0f; _solSlider.maximumValue = 3.0f; _solSlider.value = _st.solarVoltage;
	[_solSlider addTarget:self action:@selector(onChanged) forControlEvents:UIControlEventValueChanged];
	_solLabel = [[UILabel alloc] init]; _solLabel.font = [UIFont monospacedSystemFontOfSize:13.0 weight:UIFontWeightSemibold];
	_solLabel.text = [NSString stringWithFormat:@"%.2fV", _st.solarVoltage];

	_audioSwitch = [[UISwitch alloc] init]; _audioSwitch.on = _st.audioEnable;
	[_audioSwitch addTarget:self action:@selector(onChanged) forControlEvents:UIControlEventValueChanged];

	_resSwitch = [[UISwitch alloc] init]; _resSwitch.on = _st.residualEnabled;
	[_resSwitch addTarget:self action:@selector(onChanged) forControlEvents:UIControlEventValueChanged];

	_resAlphaSlider = [[UISlider alloc] init]; _resAlphaSlider.minimumValue = 0.0f; _resAlphaSlider.maximumValue = 2.0f; _resAlphaSlider.value = _st.residualAlpha;
	[_resAlphaSlider addTarget:self action:@selector(onChanged) forControlEvents:UIControlEventValueChanged];
	_resAlphaLabel = [[UILabel alloc] init]; _resAlphaLabel.font = [UIFont monospacedSystemFontOfSize:13.0 weight:UIFontWeightSemibold];
	_resAlphaLabel.text = [NSString stringWithFormat:@"%.2f", _st.residualAlpha];
}

- (void)onChanged {
	_st.batteryVoltage = _batSlider.value;
	_st.solarVoltage = _solSlider.value;
	_st.audioEnable = _audioSwitch.isOn;
	_st.residualEnabled = _resSwitch.isOn;
	_st.residualAlpha = _resAlphaSlider.value;
	_batLabel.text = [NSString stringWithFormat:@"%.2fV", _st.batteryVoltage];
	_solLabel.text = [NSString stringWithFormat:@"%.2fV", _st.solarVoltage];
	_resAlphaLabel.text = [NSString stringWithFormat:@"%.2f", _st.residualAlpha];
	if (casioemu::ios::g_toolCallbacks.setHwState) casioemu::ios::g_toolCallbacks.setHwState(_st);
}

- (NSInteger)tableView:(UITableView*)tv numberOfRowsInSection:(NSInteger)section { return 5; }

- (UITableViewCell*)tableView:(UITableView*)tv cellForRowAtIndexPath:(NSIndexPath*)indexPath {
	UITableViewCell* cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
	cell.selectionStyle = UITableViewCellSelectionStyleNone;
	auto addSlider = ^(NSString* title, UISlider* sl, UILabel* lbl) {
		UILabel* t = [[UILabel alloc] init]; t.text = title; t.translatesAutoresizingMaskIntoConstraints = NO;
		[t setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
		sl.translatesAutoresizingMaskIntoConstraints = NO; lbl.translatesAutoresizingMaskIntoConstraints = NO;
		[sl removeFromSuperview]; [lbl removeFromSuperview];
		[cell.contentView addSubview:t]; [cell.contentView addSubview:sl]; [cell.contentView addSubview:lbl];
		[NSLayoutConstraint activateConstraints:@[
			[t.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16.0],
			[t.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
			[sl.leadingAnchor constraintEqualToAnchor:t.trailingAnchor constant:10.0],
			[sl.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
			[lbl.leadingAnchor constraintEqualToAnchor:sl.trailingAnchor constant:8.0],
			[lbl.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16.0],
			[lbl.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
			[lbl.widthAnchor constraintEqualToConstant:48.0]
		]];
	};
	if (indexPath.row == 0) addSlider(@"Battery", _batSlider, _batLabel);
	else if (indexPath.row == 1) addSlider(@"Solar", _solSlider, _solLabel);
	else if (indexPath.row == 2) { cell.textLabel.text = @"Audio Output"; cell.accessoryView = _audioSwitch; }
	else if (indexPath.row == 3) { cell.textLabel.text = @"LCD Residual"; cell.accessoryView = _resSwitch; }
	else addSlider(@"Residual Alpha", _resAlphaSlider, _resAlphaLabel);
	return cell;
}

- (void)onDone { [self dismissViewControllerAnimated:YES completion:nil]; }
@end

@interface CasioToolSheetViewController : UITableViewController
@end

static int ToolCategoryForName(const std::string& name) {
	auto has = [&](const char* sub) { return name.find(sub) != std::string::npos; };
	if (has("Code") || has("Disas") || has("Call") || has("Break") || has("Watch")) return 0;
	if (has("Memory") || has("Hex") || has("RAM") || has("ROM") || has("Flash") || has("Address") || has("Variable") || has("Hw") || has("HW") || has("5800")) return 1;
	return 2;
}

@implementation CasioToolSheetViewController {
	std::vector<int> _toolGroups[3];
}

- (instancetype)init {
	self = [super initWithStyle:UITableViewStyleInsetGrouped];
	if (self) {
		for (int i = 0; i < static_cast<int>(casioemu::ios::g_toolCallbacks.toolNames.size()); ++i) {
			int cat = ToolCategoryForName(casioemu::ios::g_toolCallbacks.toolNames[i]);
			_toolGroups[cat].push_back(i);
		}
	}
	return self;
}

- (void)viewDidLoad {
	[super viewDidLoad];
	self.title = LocalizedSheetString(nullptr, "Tools", "Công cụ", "工具", "ツール", "도구", "Инструменты", "Outils", "Werkzeuge", "Herramientas");
	self.tableView.rowHeight = 44.0;
	self.tableView.estimatedRowHeight = 44.0;
	NSString* doneTitle = LocalizedSheetString(nullptr, "Done", "Xong", "完成", "完了", "완료", "Готово", "Terminé", "Fertig", "Listo");
	self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
	    initWithTitle:doneTitle
	            style:UIBarButtonItemStyleDone
	           target:self
	           action:@selector(onDone)];
}

- (void)onDone {
	[self dismissViewControllerAnimated:YES completion:nil];
}

- (NSInteger)logicalSection:(NSInteger)section {
	return casioemu::ios::IsIpad() ? (section + 1) : section;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView*)tableView {
	// logical: 0=Controls(iPhone only), 1=CPU & Flow, 2=Memory & HW, 3=Utilities, 4=Session
	return casioemu::ios::IsIpad() ? 4 : 5;
}

- (NSString*)tableView:(UITableView*)tableView titleForHeaderInSection:(NSInteger)section {
	NSInteger sec = [self logicalSection:section];
	if (sec == 0)
		return LocalizedSheetString(nullptr, "Controls", "Điều khiển", "控制", "コントロール", "제어", "Управление", "Contrôles", "Steuerung", "Controles");
	if (sec == 1) return @"CPU & Flow";
	if (sec == 2) return @"Memory & Hardware";
	if (sec == 3) return @"Utilities";
	return LocalizedSheetString(nullptr, "Session", "Phiên", "会话", "セッション", "세션", "Сеанс", "Session", "Sitzung", "Sesión");
}

- (NSInteger)tableView:(UITableView*)tableView numberOfRowsInSection:(NSInteger)section {
	NSInteger sec = [self logicalSection:section];
	if (sec == 0) return 4;
	if (sec >= 1 && sec <= 3) return static_cast<NSInteger>(_toolGroups[sec - 1].size());
	return 2;
}

- (UITableViewCell*)tableView:(UITableView*)tableView cellForRowAtIndexPath:(NSIndexPath*)indexPath {
	static NSString* cellId = @"CasioToolCell";
	UITableViewCell* cell = [tableView dequeueReusableCellWithIdentifier:cellId];
	if (!cell) {
		cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cellId];
	}
	cell.accessoryType = UITableViewCellAccessoryNone;
	cell.textLabel.textColor = [UIColor labelColor];
	cell.imageView.tintColor = [UIColor systemBlueColor];
	cell.imageView.image = nil;

	NSInteger sec = [self logicalSection:indexPath.section];
	if (sec == 0) {
		if (indexPath.row == 0) {
			bool paused = casioemu::ios::g_toolCallbacks.isPaused ? casioemu::ios::g_toolCallbacks.isPaused() : false;
			cell.textLabel.text = paused
			    ? LocalizedSheetString("CodeViewer.Continue", "Resume", "Tiếp tục", "继续运行", "実行を継続", "계속", "Продолжить", "Continuer", "Fortsetzen", "Continuar")
			    : LocalizedSheetString("CodeViewer.Pause", "Pause", "Tạm dừng", "暂停", "一時停止", "일시 중지", "Пауза", "Pause", "Pause", "Pausa");
			cell.imageView.image = [UIImage systemImageNamed:(paused ? @"play.fill" : @"pause.fill")];
		} else if (indexPath.row == 1) {
			int spd = casioemu::ios::g_toolCallbacks.getSpeedMode ? casioemu::ios::g_toolCallbacks.getSpeedMode() : 0;
			NSString* speedLabel = LocalizedSheetString(nullptr, "Speed", "Tốc độ", "速度", "速度", "속도", "Скорость", "Vitesse", "Tempo", "Velocidad");
			cell.textLabel.text = [NSString stringWithFormat:@"%@: %dx", speedLabel, (spd == 2) ? 4 : ((spd == 1) ? 2 : 1)];
			cell.imageView.image = [UIImage systemImageNamed:@"hare.fill"];
		} else if (indexPath.row == 2) {
			cell.textLabel.text = LocalizedSheetString(nullptr, "Reset Calculator", "Đặt lại máy tính", "重置计算器", "電卓をリセット", "계산기 재설정", "Сбросить калькулятор", "Réinitialiser la calculatrice", "Rechner zurücksetzen", "Reiniciar calculadora");
			cell.imageView.image = [UIImage systemImageNamed:@"arrow.counterclockwise"];
		} else {
			cell.textLabel.text = LocalizedSheetString("ScreenshotBtn", "Screenshot", "Chụp màn hình", "截屏", "スクリーンショット", "스크린샷", "Снимок экрана", "Capture d'écran", "Screenshot", "Captura de pantalla");
			cell.imageView.image = [UIImage systemImageNamed:@"camera.fill"];
		}
	} else if (sec >= 1 && sec <= 3) {
		const auto& grp = _toolGroups[sec - 1];
		if (indexPath.row >= 0 && indexPath.row < static_cast<NSInteger>(grp.size())) {
			int idx = grp[indexPath.row];
			cell.textLabel.text = [NSString stringWithUTF8String:casioemu::ios::g_toolCallbacks.toolNames[idx].c_str()] ?: @"Tool";
			bool isOpen = casioemu::ios::g_toolCallbacks.isToolOpen ? casioemu::ios::g_toolCallbacks.isToolOpen(idx) : false;
			cell.accessoryType = isOpen ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
		}
	} else {
		if (indexPath.row == 0) {
			cell.textLabel.text = LocalizedSheetString(nullptr, "Close All Windows", "Đóng tất cả cửa sổ", "关闭所有窗口", "すべてのウィンドウを閉じる", "모든 창 닫기", "Закрыть все окна", "Fermer toutes les fenêtres", "Alle Fenster schließen", "Cerrar todas las ventanas");
			cell.imageView.image = [UIImage systemImageNamed:@"xmark.square"];
		} else {
			cell.textLabel.text = LocalizedSheetString(nullptr, "Return to Model Menu", "Quay lại menu chọn máy", "返回机型菜单", "モデルメニューに戻る", "모델 메뉴로 돌아가기", "Вернуться в меню моделей", "Retour au menu des modèles", "Zurück zum Modellmenü", "Volver al menú de modelos");
			cell.textLabel.textColor = [UIColor systemRedColor];
			cell.imageView.tintColor = [UIColor systemRedColor];
			cell.imageView.image = SafeSystemImage(@"rectangle.portrait.and.arrow.right", @"arrow.uturn.left");
		}
	}
	return cell;
}

- (void)tableView:(UITableView*)tableView didSelectRowAtIndexPath:(NSIndexPath*)indexPath {
	[tableView deselectRowAtIndexPath:indexPath animated:YES];
	NSInteger sec = [self logicalSection:indexPath.section];
	if (sec == 0) {
		if (indexPath.row == 0 && casioemu::ios::g_toolCallbacks.togglePause) {
			casioemu::ios::g_toolCallbacks.togglePause();
			casioemu::ios::RefreshIpadQuickPill();
			[tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
		} else if (indexPath.row == 1 && casioemu::ios::g_toolCallbacks.cycleSpeedMode) {
			casioemu::ios::g_toolCallbacks.cycleSpeedMode();
			[tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
		} else if (indexPath.row == 2 && casioemu::ios::g_toolCallbacks.resetEmulator) {
			casioemu::ios::g_toolCallbacks.resetEmulator();
			[self dismissViewControllerAnimated:YES completion:nil];
		} else if (indexPath.row == 3 && casioemu::ios::g_toolCallbacks.takeScreenshot) {
			[self dismissViewControllerAnimated:YES completion:^{
				casioemu::ios::g_toolCallbacks.takeScreenshot();
			}];
		}
	} else if (sec >= 1 && sec <= 3) {
		const auto& grp = _toolGroups[sec - 1];
		if (indexPath.row >= 0 && indexPath.row < static_cast<NSInteger>(grp.size())) {
			int idx = grp[indexPath.row];
			const std::string& tname = casioemu::ios::g_toolCallbacks.toolNames[idx];
			UIViewController* nativeVC = nil;
			if (!ThemeManager::Instance().Settings().useClassicUi) {
				if (tname == "QR Code") nativeVC = [[CasioNativeQrViewController alloc] init];
				else if (tname.find("Label") != std::string::npos) nativeVC = [[CasioNativeLabelsViewController alloc] init];
				else if (tname.find("Log") != std::string::npos) nativeVC = [[CasioNativeLogsViewController alloc] init];
				else if (tname == "Hardware") nativeVC = [[CasioNativeHwViewController alloc] init];
			}
			if (nativeVC) {
				UINavigationController* nav = [[UINavigationController alloc] initWithRootViewController:nativeVC];
				nav.modalPresentationStyle = UIModalPresentationFormSheet;
				[self presentViewController:nav animated:YES completion:nil];
			} else {
				if (casioemu::ios::g_toolCallbacks.toggleTool) {
					casioemu::ios::g_toolCallbacks.toggleTool(idx);
				}
				[tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
			}
		}
	} else {
		if (indexPath.row == 0 && casioemu::ios::g_toolCallbacks.closeAllTools) {
			casioemu::ios::g_toolCallbacks.closeAllTools();
			[tableView reloadData];
		} else if (indexPath.row == 1 && casioemu::ios::g_toolCallbacks.returnToMenu) {
			[self dismissViewControllerAnimated:YES completion:^{
				casioemu::ios::g_toolCallbacks.returnToMenu();
			}];
		}
	}
}

@end


@interface CasioBrowserSettingsViewController : UITableViewController
@property (nonatomic, copy) void (^onSettingsChanged)(void);
@end

@implementation CasioBrowserSettingsViewController {
	NSArray<NSArray<NSString*>*>* _languages;
}

- (instancetype)init {
	self = [super initWithStyle:UITableViewStyleInsetGrouped];
	if (self) {
		_languages = @[
			@[@"en_US", @"English"],
			@[@"zh_CN", @"简体中文"],
			@[@"ja_JP", @"日本語"],
			@[@"vi_VN", @"Tiếng Việt"],
			@[@"ko_KR", @"한국어"],
			@[@"ru_RU", @"Русский"],
			@[@"fr_FR", @"Français"],
			@[@"de_DE", @"Deutsch"],
			@[@"es_ES", @"Español"]
		];
	}
	return self;
}

- (void)viewDidLoad {
	[super viewDidLoad];
	self.title = LocalizedSheetString(nullptr, "Settings", "Cài đặt", "设置", "設定", "설정", "Настройки", "Paramètres", "Einstellungen", "Ajustes");
	self.tableView.rowHeight = 44.0;
	self.tableView.estimatedRowHeight = 44.0;
	NSString* doneTitle = LocalizedSheetString(nullptr, "Done", "Xong", "完成", "完了", "완료", "Готово", "Terminé", "Fertig", "Listo");
	self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
	    initWithTitle:doneTitle
	            style:UIBarButtonItemStyleDone
	           target:self
	           action:@selector(onDone)];
}

- (void)onDone {
	[self dismissViewControllerAnimated:YES completion:nil];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView*)tableView {
	return 3;
}

- (NSString*)tableView:(UITableView*)tableView titleForHeaderInSection:(NSInteger)section {
	if (section == 0)
		return LocalizedSheetString(nullptr, "Appearance", "Giao diện", "外观", "外観", "화면 모드", "Оформление", "Apparence", "Erscheinungsbild", "Apariencia");
	if (section == 1)
		return LocalizedSheetString(nullptr, "General", "Chung", "通用", "一般", "일반", "Основные", "Général", "Allgemein", "General");
	return LocalizedSheetString(nullptr, "Language", "Ngôn ngữ", "语言", "言語", "언어", "Язык", "Langue", "Sprache", "Idioma");
}

- (NSInteger)tableView:(UITableView*)tableView numberOfRowsInSection:(NSInteger)section {
	if (section == 0) return 3;
	if (section == 1) return 4;
	return static_cast<NSInteger>(_languages.count);
}

- (UITableViewCell*)tableView:(UITableView*)tableView cellForRowAtIndexPath:(NSIndexPath*)indexPath {
	static NSString* cellId = @"CasioBrowserSettingsCell";
	UITableViewCell* cell = [tableView dequeueReusableCellWithIdentifier:cellId];
	if (!cell) {
		cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cellId];
	}
	cell.accessoryType = UITableViewCellAccessoryNone;
	cell.accessoryView = nil;
	cell.imageView.image = nil;
	auto& tm = ThemeManager::Instance();
	auto& settings = tm.Settings();

	if (indexPath.section == 0) {
		if (indexPath.row == 0) {
			cell.textLabel.text = LocalizedSheetString(nullptr, "Adaptive (System)", "Tự động (Hệ thống)", "跟随系统", "システムに合わせる", "시스템 설정 따름", "Как в системе", "Automatique (Système)", "Systemstandard", "Automático (Sistema)");
			cell.accessoryType = settings.followSystemTheme ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
		} else if (indexPath.row == 1) {
			cell.textLabel.text = LocalizedSheetString(nullptr, "Light Mode", "Chế độ sáng", "浅色模式", "ライトモード", "라이트 모드", "Светлая тема", "Mode clair", "Heller Modus", "Modo claro");
			cell.accessoryType = (!settings.followSystemTheme && !settings.isDarkMode) ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
		} else {
			cell.textLabel.text = LocalizedSheetString(nullptr, "Dark Mode", "Chế độ tối", "深色模式", "ダークモード", "다크 모드", "Тёмная тема", "Mode sombre", "Dunkler Modus", "Modo oscuro");
			cell.accessoryType = (!settings.followSystemTheme && settings.isDarkMode) ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
		}
	} else if (indexPath.section == 1) {
		if (indexPath.row == 0) {
			cell.textLabel.text = LocalizedSheetString(nullptr, "Haptic Feedback", "Phản hồi xúc giác", "触觉反馈", "触覚フィードバック", "햅틱 피드백", "Тактильный отклик", "Retour haptique", "Haptisches Feedback", "Respuesta háptica");
			UISwitch* sw = [[UISwitch alloc] init];
			sw.on = !setting_DisableVibration;
			[sw addTarget:self action:@selector(onToggleVibration:) forControlEvents:UIControlEventValueChanged];
			cell.accessoryView = sw;
		} else if (indexPath.row == 1) {
			cell.textLabel.text = LocalizedSheetString(nullptr, "Low Power Mode (25 FPS)", "Chế độ tiết kiệm pin (25 FPS)", "低功耗模式 (25 FPS)", "省電力モード (25 FPS)", "저전력 모드 (25 FPS)", "Энергосбережение (25 FPS)", "Mode économie (25 FPS)", "Energiesparmodus (25 FPS)", "Modo bajo consumo (25 FPS)");
			UISwitch* sw = [[UISwitch alloc] init];
			sw.on = settings.lowPerformanceMode;
			[sw addTarget:self action:@selector(onToggleLowPower:) forControlEvents:UIControlEventValueChanged];
			cell.accessoryView = sw;
		} else if (indexPath.row == 2) {
			cell.textLabel.text = LocalizedSheetString(nullptr, "Limit Emulator Speed", "Giới hạn tốc độ giả lập", "限制模拟器速度", "エミュレータ速度を制限", "에뮬레이터 속도 제한", "Ограничить скорость", "Limiter la vitesse", "Emulator-Tempo begrenzen", "Limitar velocidad");
			UISwitch* sw = [[UISwitch alloc] init];
			sw.on = settings.limitEmuSpeed;
			[sw addTarget:self action:@selector(onToggleLimitSpeed:) forControlEvents:UIControlEventValueChanged];
			cell.accessoryView = sw;
		} else {
			cell.textLabel.text = @"UI Style";
			NSString* curTitle = settings.useClassicUi ? @"Classic (ImGui)"
			    : (casioemu::ios::IsIpad() ? @"iPad" : @"iPhone");
			UIButton* btn = MakeNativeDropdownButton(curTitle);
			__weak CasioBrowserSettingsViewController* weakSelf = self;
			UIAction* iphoneAct = [UIAction actionWithTitle:@"iPhone" image:[UIImage systemImageNamed:@"iphone"] identifier:nil handler:^(UIAction* a) {
				CasioBrowserSettingsViewController* strongSelf = weakSelf;
				if (strongSelf) [strongSelf applyUiStyle:0];
			}];
			if (!settings.useClassicUi && !casioemu::ios::IsIpad()) iphoneAct.state = UIMenuElementStateOn;
			UIAction* ipadAct = [UIAction actionWithTitle:@"iPad" image:[UIImage systemImageNamed:@"ipad"] identifier:nil handler:^(UIAction* a) {
				CasioBrowserSettingsViewController* strongSelf = weakSelf;
				if (strongSelf) [strongSelf applyUiStyle:1];
			}];
			if (!settings.useClassicUi && casioemu::ios::IsIpad()) ipadAct.state = UIMenuElementStateOn;
			UIAction* classicAct = [UIAction actionWithTitle:@"Classic (ImGui)" image:[UIImage systemImageNamed:@"terminal"] identifier:nil handler:^(UIAction* a) {
				CasioBrowserSettingsViewController* strongSelf = weakSelf;
				if (strongSelf) [strongSelf applyUiStyle:2];
			}];
			if (settings.useClassicUi) classicAct.state = UIMenuElementStateOn;
			btn.menu = [UIMenu menuWithTitle:@"" children:@[iphoneAct, ipadAct, classicAct]];
			btn.showsMenuAsPrimaryAction = YES;
			cell.accessoryView = btn;
		}
	} else {
		NSArray<NSString*>* item = _languages[indexPath.row];
		cell.textLabel.text = item[1];
		std::string cur = g_local.GetCurrentLanguage();
		BOOL isCur = (cur == [item[0] UTF8String]);
		cell.accessoryType = isCur ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
	}
	return cell;
}

- (void)onToggleVibration:(UISwitch*)sender {
	setting_DisableVibration = !sender.isOn;
}

- (void)onToggleLowPower:(UISwitch*)sender {
	auto& tm = ThemeManager::Instance();
	tm.Settings().lowPerformanceMode = sender.isOn;
	tm.SaveSettings();
}

- (void)onToggleLimitSpeed:(UISwitch*)sender {
	auto& tm = ThemeManager::Instance();
	tm.Settings().limitEmuSpeed = sender.isOn;
	tm.SaveSettings();
}

- (void)applyUiStyle:(int)style {
	auto& tm = ThemeManager::Instance();
	if (style == 2) {
		tm.Settings().useClassicUi = true;
		tm.SaveSettings();
		[self dismissViewControllerAnimated:YES completion:^{
			casioemu::ios::HideNativeModelBrowser(false);
		}];
	} else {
		tm.Settings().useClassicUi = false;
		tm.SaveSettings();
		casioemu::ios::SetUseIpadUi(style == 1);
		[self dismissViewControllerAnimated:YES completion:^{
			casioemu::ios::ShowNativeModelBrowser(casioemu::ios::g_browserCallbacks);
		}];
	}
}

- (void)tableView:(UITableView*)tableView didSelectRowAtIndexPath:(NSIndexPath*)indexPath {
	[tableView deselectRowAtIndexPath:indexPath animated:YES];
	auto& tm = ThemeManager::Instance();
	auto& settings = tm.Settings();
	if (indexPath.section == 0) {
		if (indexPath.row == 0) {
			settings.followSystemTheme = true;
			tm.SaveSettings();
		} else if (indexPath.row == 1) {
			tm.SetLightMode();
		} else {
			tm.SetDarkMode();
		}
		UIUserInterfaceStyle uiStyle = settings.followSystemTheme
		    ? UIUserInterfaceStyleUnspecified
		    : (settings.isDarkMode ? UIUserInterfaceStyleDark : UIUserInterfaceStyleLight);
		if (casioemu::ios::g_browserNavController) {
			casioemu::ios::g_browserNavController.overrideUserInterfaceStyle = uiStyle;
		}
		if (casioemu::ios::g_ipadBrowserHostController) {
			casioemu::ios::g_ipadBrowserHostController.overrideUserInterfaceStyle = uiStyle;
		}
		if (casioemu::ios::g_ipadBrowserSplitController) {
			casioemu::ios::g_ipadBrowserSplitController.overrideUserInterfaceStyle = uiStyle;
		}
		if (self.navigationController) {
			self.navigationController.overrideUserInterfaceStyle = uiStyle;
		}
		[tableView reloadSections:[NSIndexSet indexSetWithIndex:0] withRowAnimation:UITableViewRowAnimationNone];
	} else if (indexPath.section == 2) {
		NSString* code = _languages[indexPath.row][0];
		std::string codeStr = [code UTF8String];
		strncpy(settings.language, codeStr.c_str(), sizeof(settings.language) - 1);
		settings.language[sizeof(settings.language) - 1] = '\0';
		g_local.ChangeLanguage(codeStr);
		tm.RequestFontRebuild();
		tm.SaveSettings();
		self.title = LocalizedSheetString(nullptr, "Settings", "Cài đặt", "设置", "設定", "설정", "Настройки", "Paramètres", "Einstellungen", "Ajustes");
		NSString* doneTitle = LocalizedSheetString(nullptr, "Done", "Xong", "完成", "完了", "완료", "Готово", "Terminé", "Fertig", "Listo");
		self.navigationItem.rightBarButtonItem.title = doneTitle;
		[tableView reloadData];
		if (self.onSettingsChanged) self.onSettingsChanged();
	}
}

@end


@interface CasioModelPreviewViewController : UIViewController
- (instancetype)initWithModel:(const casioemu::ios::NativeModelEntry&)model;
@end

@implementation CasioModelPreviewViewController {
	casioemu::ios::NativeModelEntry _model;
}

- (instancetype)initWithModel:(const casioemu::ios::NativeModelEntry&)model {
	self = [super init];
	if (self) {
		_model = model;
	}
	return self;
}

- (void)viewDidLoad {
	[super viewDidLoad];
	self.view.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];

	UIStackView* stack = [[UIStackView alloc] init];
	stack.axis = UILayoutConstraintAxisVertical;
	stack.spacing = 10.0;
	stack.alignment = UIStackViewAlignmentCenter;
	stack.translatesAutoresizingMaskIntoConstraints = NO;
	[self.view addSubview:stack];

	[NSLayoutConstraint activateConstraints:@[
		[stack.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:16.0],
		[stack.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor constant:-16.0],
		[stack.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16.0],
		[stack.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16.0]
	]];

	UIImage* faceImg = nil;
	if (!_model.interfaceImagePath.empty()) {
		NSString* imgPath = [NSString stringWithUTF8String:_model.interfaceImagePath.c_str()];
		if (imgPath) faceImg = [UIImage imageWithContentsOfFile:imgPath];
	}
	if (faceImg) {
		UIImageView* iv = [[UIImageView alloc] initWithImage:faceImg];
		iv.contentMode = UIViewContentModeScaleAspectFit;
		iv.translatesAutoresizingMaskIntoConstraints = NO;
		iv.layer.cornerRadius = 12.0;
		iv.clipsToBounds = YES;
		[stack addArrangedSubview:iv];
		[NSLayoutConstraint activateConstraints:@[
			[iv.heightAnchor constraintLessThanOrEqualToConstant:260.0],
			[iv.widthAnchor constraintLessThanOrEqualToConstant:240.0]
		]];
	} else {
		UIImageSymbolConfiguration* cfg = [UIImageSymbolConfiguration configurationWithPointSize:48.0 weight:UIImageSymbolWeightMedium];
		UIImageView* iv = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:(_model.realhw ? @"cpu" : @"function") withConfiguration:cfg]];
		iv.tintColor = _model.realhw ? [UIColor systemOrangeColor] : [UIColor systemBlueColor];
		[stack addArrangedSubview:iv];
	}

	UILabel* titleLbl = [[UILabel alloc] init];
	titleLbl.text = [NSString stringWithUTF8String:_model.name.c_str()] ?: @"Model";
	titleLbl.font = [UIFont systemFontOfSize:20.0 weight:UIFontWeightBold];
	titleLbl.textAlignment = NSTextAlignmentCenter;
	titleLbl.numberOfLines = 2;
	[stack addArrangedSubview:titleLbl];

	NSMutableArray<NSString*>* meta = [NSMutableArray array];
	if (!_model.id.empty()) [meta addObject:[NSString stringWithUTF8String:_model.id.c_str()]];
	if (!_model.version.empty()) [meta addObject:[NSString stringWithUTF8String:_model.version.c_str()]];
	if (!_model.type.empty()) [meta addObject:[NSString stringWithUTF8String:_model.type.c_str()]];
	[meta addObject:(_model.realhw ? @"Real HW" : @"Emu")];

	UILabel* subLbl = [[UILabel alloc] init];
	subLbl.text = [meta componentsJoinedByString:@" • "];
	subLbl.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];
	subLbl.textColor = [UIColor secondaryLabelColor];
	subLbl.textAlignment = NSTextAlignmentCenter;
	subLbl.numberOfLines = 2;
	[stack addArrangedSubview:subLbl];

	if (!_model.checksum.empty()) {
		UILabel* sumLbl = [[UILabel alloc] init];
		sumLbl.text = [NSString stringWithFormat:@"CRC: %s", _model.checksum.c_str()];
		sumLbl.font = [UIFont monospacedSystemFontOfSize:12.0 weight:UIFontWeightRegular];
		sumLbl.textColor = [UIColor tertiaryLabelColor];
		[stack addArrangedSubview:sumLbl];
	}

	self.preferredContentSize = CGSizeMake(280.0, faceImg ? 390.0 : 210.0);
}

@end

@interface CasioModelButtonsViewController : UIViewController <UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate>
- (instancetype)initWithModel:(const casioemu::ios::NativeModelEntry&)model
                       config:(casioemu::ios::NativeModelAdvancedConfig*)config
                     onChange:(void (^)(void))onChange;
@end

@implementation CasioModelButtonsViewController {
	casioemu::ios::NativeModelEntry _model;
	casioemu::ios::NativeModelAdvancedConfig* _config;
	void (^_onChange)(void);
	UIScrollView* _previewScroll;
	UIView* _canvasView;
	UIImageView* _faceImageView;
	NSMutableArray<UIButton*>* _overlayButtons;
	UITableView* _listTable;
	UIView* _inspectorView;
	UITextField* _keyNameField;
	UITextField* _kikoField;
	UITextField* _xField;
	UITextField* _yField;
	UITextField* _wField;
	UITextField* _hField;
	UILabel* _boardNoteLabel;
	NSInteger _selectedIndex;
	BOOL _showingList;
	CGFloat _canvasW;
	CGFloat _canvasH;
}

- (instancetype)initWithModel:(const casioemu::ios::NativeModelEntry&)model
                       config:(casioemu::ios::NativeModelAdvancedConfig*)config
                     onChange:(void (^)(void))onChange {
	self = [super init];
	if (self) {
		_model = model;
		_config = config;
		_onChange = [onChange copy];
		_selectedIndex = (config && !config->buttons.empty()) ? 0 : -1;
		_overlayButtons = [NSMutableArray array];
		_showingList = NO;
	}
	return self;
}

- (void)viewDidLoad {
	[super viewDidLoad];
	self.title = @"Button Editor";
	self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];

	self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
	    initWithImage:[UIImage systemImageNamed:@"list.bullet"]
	            style:UIBarButtonItemStylePlain
	           target:self
	           action:@selector(onToggleList)];

	UIImage* faceImg = nil;
	if (!_model.interfaceImagePath.empty()) {
		NSString* p = [NSString stringWithUTF8String:_model.interfaceImagePath.c_str()];
		if (p && ![[p lowercaseString] hasSuffix:@".svg"]) {
			faceImg = [UIImage imageWithContentsOfFile:p];
		}
	}
	int srcX = 0, srcY = 0, srcW = 0, srcH = 0;
	int dstW = 0, dstH = 0;
	if (_config) {
		dstW = _config->interfaceWidth;
		dstH = _config->interfaceHeight;
		for (const auto& sp : _config->sprites) {
			if (sp.name == "rsd_interface") {
				srcX = sp.sx; srcY = sp.sy; srcW = sp.sw; srcH = sp.sh;
				if (sp.dw > 0) dstW = sp.dw;
				if (sp.dh > 0) dstH = sp.dh;
				break;
			}
		}
	}
	if (faceImg && faceImg.CGImage && srcW > 0 && srcH > 0) {
		CGRect cropRect = CGRectMake(srcX * faceImg.scale, srcY * faceImg.scale, srcW * faceImg.scale, srcH * faceImg.scale);
		CGImageRef cropped = CGImageCreateWithImageInRect(faceImg.CGImage, cropRect);
		if (cropped) {
			faceImg = [UIImage imageWithCGImage:cropped scale:faceImg.scale orientation:faceImg.imageOrientation];
			CGImageRelease(cropped);
		}
	}
	_canvasW = (dstW > 0) ? dstW : (faceImg ? faceImg.size.width : 400.0);
	_canvasH = (dstH > 0) ? dstH : (faceImg ? faceImg.size.height : 700.0);
	if (_canvasW <= 0) _canvasW = 400.0;
	if (_canvasH <= 0) _canvasH = 700.0;

	_previewScroll = [[UIScrollView alloc] init];
	_previewScroll.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
	_previewScroll.layer.cornerRadius = 12.0;
	_previewScroll.translatesAutoresizingMaskIntoConstraints = NO;
	[self.view addSubview:_previewScroll];

	_canvasView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, _canvasW, _canvasH)];
	[_previewScroll addSubview:_canvasView];

	_faceImageView = [[UIImageView alloc] initWithFrame:_canvasView.bounds];
	_faceImageView.contentMode = UIViewContentModeScaleToFill;
	_faceImageView.image = faceImg;
	if (!faceImg) {
		_faceImageView.backgroundColor = [UIColor tertiarySystemGroupedBackgroundColor];
	}
	[_canvasView addSubview:_faceImageView];

	_inspectorView = [[UIView alloc] init];
	_inspectorView.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
	_inspectorView.layer.cornerRadius = 12.0;
	_inspectorView.translatesAutoresizingMaskIntoConstraints = NO;
	[self.view addSubview:_inspectorView];

	_listTable = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
	_listTable.dataSource = self;
	_listTable.delegate = self;
	_listTable.hidden = YES;
	_listTable.translatesAutoresizingMaskIntoConstraints = NO;
	[self.view addSubview:_listTable];

	[self buildInspector];
	[self rebuildOverlays];
	[self syncInspectorFromSelection];

	UILayoutGuide* safe = self.view.safeAreaLayoutGuide;
	[NSLayoutConstraint activateConstraints:@[
		[_previewScroll.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8.0],
		[_previewScroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:12.0],
		[_previewScroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-12.0],
		[_previewScroll.bottomAnchor constraintEqualToAnchor:_inspectorView.topAnchor constant:-10.0],

		[_inspectorView.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:12.0],
		[_inspectorView.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-12.0],
		[_inspectorView.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-10.0],

		[_listTable.topAnchor constraintEqualToAnchor:safe.topAnchor],
		[_listTable.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
		[_listTable.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
		[_listTable.bottomAnchor constraintEqualToAnchor:_inspectorView.topAnchor constant:-8.0]
	]];
}

- (void)viewDidLayoutSubviews {
	[super viewDidLayoutSubviews];
	CGSize avail = _previewScroll.bounds.size;
	if (avail.width > 10 && avail.height > 10) {
		CGFloat scale = MIN((avail.width - 16.0) / _canvasW, (avail.height - 16.0) / _canvasH);
		if (scale <= 0) scale = 1.0;
		_canvasView.transform = CGAffineTransformIdentity;
		_canvasView.frame = CGRectMake(0, 0, _canvasW * scale, _canvasH * scale);
		_faceImageView.frame = _canvasView.bounds;
		_previewScroll.contentSize = _canvasView.bounds.size;
		CGFloat ox = MAX(0.0, (avail.width - _canvasView.bounds.size.width) * 0.5);
		CGFloat oy = MAX(0.0, (avail.height - _canvasView.bounds.size.height) * 0.5);
		_canvasView.center = CGPointMake(ox + _canvasView.bounds.size.width * 0.5, oy + _canvasView.bounds.size.height * 0.5);
		[self layoutOverlaysForScale:scale];
	}
}

- (UITextField*)makeInspectorField:(NSString*)ph numeric:(BOOL)num {
	UITextField* tf = [[UITextField alloc] init];
	tf.borderStyle = UITextBorderStyleRoundedRect;
	tf.font = [UIFont monospacedSystemFontOfSize:13.0 weight:UIFontWeightRegular];
	tf.placeholder = ph;
	tf.delegate = self;
	tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
	tf.autocorrectionType = UITextAutocorrectionTypeNo;
	if (num) tf.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
	[tf addTarget:self action:@selector(onFieldChanged:) forControlEvents:UIControlEventEditingChanged];
	return tf;
}

- (void)buildInspector {
	UIStackView* root = [[UIStackView alloc] init];
	root.axis = UILayoutConstraintAxisVertical;
	root.spacing = 8.0;
	root.translatesAutoresizingMaskIntoConstraints = NO;
	[_inspectorView addSubview:root];
	[NSLayoutConstraint activateConstraints:@[
		[root.topAnchor constraintEqualToAnchor:_inspectorView.topAnchor constant:10.0],
		[root.bottomAnchor constraintEqualToAnchor:_inspectorView.bottomAnchor constant:-10.0],
		[root.leadingAnchor constraintEqualToAnchor:_inspectorView.leadingAnchor constant:12.0],
		[root.trailingAnchor constraintEqualToAnchor:_inspectorView.trailingAnchor constant:-12.0]
	]];

	_keyNameField = [self makeInspectorField:@"Key Name" numeric:NO];
	_kikoField = [self makeInspectorField:@"KIKO (0x..)" numeric:NO];
	UIStackView* row1 = [[UIStackView alloc] initWithArrangedSubviews:@[_keyNameField, _kikoField]];
	row1.axis = UILayoutConstraintAxisHorizontal;
	row1.spacing = 8.0;
	[_kikoField.widthAnchor constraintEqualToConstant:105.0].active = YES;
	[root addArrangedSubview:row1];

	_xField = [self makeInspectorField:@"X" numeric:YES];
	_yField = [self makeInspectorField:@"Y" numeric:YES];
	_wField = [self makeInspectorField:@"W" numeric:YES];
	_hField = [self makeInspectorField:@"H" numeric:YES];
	UIStackView* row2 = [[UIStackView alloc] initWithArrangedSubviews:@[_xField, _yField, _wField, _hField]];
	row2.axis = UILayoutConstraintAxisHorizontal;
	row2.distribution = UIStackViewDistributionFillEqually;
	row2.spacing = 6.0;
	[root addArrangedSubview:row2];

	_boardNoteLabel = [[UILabel alloc] init];
	_boardNoteLabel.text = @"Button geometry is read from board.svg.";
	_boardNoteLabel.font = [UIFont systemFontOfSize:12.0];
	_boardNoteLabel.textColor = [UIColor secondaryLabelColor];
	_boardNoteLabel.hidden = !(_config && _config->isBoardModel);
	row2.hidden = (_config && _config->isBoardModel);
	[root addArrangedSubview:_boardNoteLabel];
}

- (void)rebuildOverlays {
	for (UIButton* b in _overlayButtons) [b removeFromSuperview];
	[_overlayButtons removeAllObjects];
	if (!_config) return;
	for (NSInteger i = 0; i < static_cast<NSInteger>(_config->buttons.size()); ++i) {
		UIButton* btn = [UIButton buttonWithType:UIButtonTypeCustom];
		btn.tag = i;
		btn.layer.borderWidth = 1.5;
		btn.layer.cornerRadius = 3.0;
		[btn addTarget:self action:@selector(onTapOverlay:) forControlEvents:UIControlEventTouchUpInside];
		[_canvasView addSubview:btn];
		[_overlayButtons addObject:btn];
	}
	[self updateOverlayColors];
}

- (void)layoutOverlaysForScale:(CGFloat)scale {
	if (!_config) return;
	for (NSInteger i = 0; i < static_cast<NSInteger>(_overlayButtons.count) && i < static_cast<NSInteger>(_config->buttons.size()); ++i) {
		const auto& b = _config->buttons[i];
		_overlayButtons[i].frame = CGRectMake(b.x * scale, b.y * scale, MAX(8.0, b.w * scale), MAX(8.0, b.h * scale));
	}
}

- (void)updateOverlayColors {
	for (NSInteger i = 0; i < static_cast<NSInteger>(_overlayButtons.count); ++i) {
		BOOL sel = (i == _selectedIndex);
		_overlayButtons[i].layer.borderColor = (sel ? [UIColor systemBlueColor] : [[UIColor systemGreenColor] colorWithAlphaComponent:0.75]).CGColor;
		_overlayButtons[i].backgroundColor = sel ? [[UIColor systemBlueColor] colorWithAlphaComponent:0.28] : [[UIColor systemGreenColor] colorWithAlphaComponent:0.10];
	}
}

- (void)onTapOverlay:(UIButton*)sender {
	_selectedIndex = sender.tag;
	[self updateOverlayColors];
	[self syncInspectorFromSelection];
}

- (void)onToggleList {
	_showingList = !_showingList;
	_listTable.hidden = !_showingList;
	_previewScroll.hidden = _showingList;
	if (_showingList) [_listTable reloadData];
}

- (void)syncInspectorFromSelection {
	if (!_config || _selectedIndex < 0 || _selectedIndex >= static_cast<NSInteger>(_config->buttons.size())) return;
	const auto& b = _config->buttons[_selectedIndex];
	_keyNameField.text = [NSString stringWithUTF8String:b.keyname.c_str()] ?: @"";
	_kikoField.text = [NSString stringWithFormat:@"0x%X", b.kiko];
	_xField.text = [NSString stringWithFormat:@"%d", b.x];
	_yField.text = [NSString stringWithFormat:@"%d", b.y];
	_wField.text = [NSString stringWithFormat:@"%d", b.w];
	_hField.text = [NSString stringWithFormat:@"%d", b.h];
}

- (void)onFieldChanged:(UITextField*)sender {
	if (!_config || _selectedIndex < 0 || _selectedIndex >= static_cast<NSInteger>(_config->buttons.size())) return;
	auto& b = _config->buttons[_selectedIndex];
	b.keyname = std::string([(_keyNameField.text ?: @"") UTF8String]);
	const char* kStr = [(_kikoField.text ?: @"0") UTF8String];
	b.kiko = static_cast<int>(strtol(kStr, nullptr, 16));
	if (!_config->isBoardModel) {
		b.x = [_xField.text intValue];
		b.y = [_yField.text intValue];
		b.w = MAX(1, [_wField.text intValue]);
		b.h = MAX(1, [_hField.text intValue]);
		[self viewDidLayoutSubviews];
	}
	if (_onChange) _onChange();
}

- (BOOL)textFieldShouldReturn:(UITextField*)textField {
	[textField resignFirstResponder];
	return YES;
}

- (NSInteger)tableView:(UITableView*)tableView numberOfRowsInSection:(NSInteger)section {
	return _config ? static_cast<NSInteger>(_config->buttons.size()) : 0;
}

- (UITableViewCell*)tableView:(UITableView*)tableView cellForRowAtIndexPath:(NSIndexPath*)indexPath {
	UITableViewCell* cell = [tableView dequeueReusableCellWithIdentifier:@"BtnCell"];
	if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"BtnCell"];
	const auto& b = _config->buttons[indexPath.row];
	cell.textLabel.text = b.keyname.empty() ? [NSString stringWithFormat:@"Button %ld", (long)indexPath.row] : [NSString stringWithUTF8String:b.keyname.c_str()];
	cell.detailTextLabel.text = [NSString stringWithFormat:@"0x%X", b.kiko];
	cell.accessoryType = (indexPath.row == _selectedIndex) ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
	return cell;
}

- (void)tableView:(UITableView*)tableView didSelectRowAtIndexPath:(NSIndexPath*)indexPath {
	[tableView deselectRowAtIndexPath:indexPath animated:YES];
	_selectedIndex = indexPath.row;
	[self updateOverlayColors];
	[self syncInspectorFromSelection];
	[self onToggleList];
}
@end

@interface CasioModelSpriteDetailViewController : UITableViewController
- (instancetype)initWithSprite:(casioemu::ios::NativeSpriteEntry*)sprite
                     imagePath:(const std::string&)imagePath
                      onChange:(void (^)(void))onChange;
@end

@implementation CasioModelSpriteDetailViewController {
	casioemu::ios::NativeSpriteEntry* _sprite;
	std::string _imagePath;
	void (^_onChange)(void);
	UITextField* _fields[8];
}

- (instancetype)initWithSprite:(casioemu::ios::NativeSpriteEntry*)sprite
                     imagePath:(const std::string&)imagePath
                      onChange:(void (^)(void))onChange {
	self = [super initWithStyle:UITableViewStyleInsetGrouped];
	if (self) {
		_sprite = sprite;
		_imagePath = imagePath;
		_onChange = [onChange copy];
	}
	return self;
}

- (void)viewDidLoad {
	[super viewDidLoad];
	self.title = _sprite ? ([NSString stringWithUTF8String:_sprite->name.c_str()] ?: @"Sprite") : @"Sprite";
	self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
	int vals[8] = {
		_sprite ? _sprite->sx : 0, _sprite ? _sprite->sy : 0, _sprite ? _sprite->sw : 0, _sprite ? _sprite->sh : 0,
		_sprite ? _sprite->dx : 0, _sprite ? _sprite->dy : 0, _sprite ? _sprite->dw : 0, _sprite ? _sprite->dh : 0
	};
	for (int i = 0; i < 8; ++i) {
		UITextField* tf = [[UITextField alloc] init];
		tf.text = [NSString stringWithFormat:@"%d", vals[i]];
		tf.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
		tf.textAlignment = NSTextAlignmentRight;
		tf.tag = i;
		tf.translatesAutoresizingMaskIntoConstraints = NO;
		[tf addTarget:self action:@selector(onValChanged:) forControlEvents:UIControlEventEditingChanged];
		_fields[i] = tf;
	}
}

- (void)onValChanged:(UITextField*)sender {
	if (!_sprite) return;
	int v = [sender.text intValue];
	switch (sender.tag) {
		case 0: _sprite->sx = v; break;
		case 1: _sprite->sy = v; break;
		case 2: _sprite->sw = v; break;
		case 3: _sprite->sh = v; break;
		case 4: _sprite->dx = v; break;
		case 5: _sprite->dy = v; break;
		case 6: _sprite->dw = v; break;
		case 7: _sprite->dh = v; break;
	}
	if (_onChange) _onChange();
}

- (NSInteger)numberOfSectionsInTableView:(UITableView*)tableView { return 2; }

- (NSString*)tableView:(UITableView*)tableView titleForHeaderInSection:(NSInteger)section {
	return (section == 0) ? @"Source Rect" : @"Dest Rect";
}

- (NSInteger)tableView:(UITableView*)tableView numberOfRowsInSection:(NSInteger)section { return 4; }

- (UITableViewCell*)tableView:(UITableView*)tableView cellForRowAtIndexPath:(NSIndexPath*)indexPath {
	UITableViewCell* cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
	cell.selectionStyle = UITableViewCellSelectionStyleNone;
	NSArray<NSString*>* titles = (indexPath.section == 0)
	    ? @[@"Src X", @"Src Y", @"Src W", @"Src H"]
	    : @[@"Dest X", @"Dest Y", @"Dest W", @"Dest H"];
	cell.textLabel.text = titles[indexPath.row];
	UITextField* tf = _fields[indexPath.section * 4 + indexPath.row];
	[tf removeFromSuperview];
	[cell.contentView addSubview:tf];
	[NSLayoutConstraint activateConstraints:@[
		[tf.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16.0],
		[tf.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
		[tf.widthAnchor constraintEqualToConstant:110.0]
	]];
	return cell;
}
@end

@interface CasioModelSpritesViewController : UITableViewController
- (instancetype)initWithModel:(const casioemu::ios::NativeModelEntry&)model
                       config:(casioemu::ios::NativeModelAdvancedConfig*)config
                     onChange:(void (^)(void))onChange;
@end

@implementation CasioModelSpritesViewController {
	casioemu::ios::NativeModelEntry _model;
	casioemu::ios::NativeModelAdvancedConfig* _config;
	void (^_onChange)(void);
}

- (instancetype)initWithModel:(const casioemu::ios::NativeModelEntry&)model
                       config:(casioemu::ios::NativeModelAdvancedConfig*)config
                     onChange:(void (^)(void))onChange {
	self = [super initWithStyle:UITableViewStyleInsetGrouped];
	if (self) {
		_model = model;
		_config = config;
		_onChange = [onChange copy];
	}
	return self;
}

- (void)viewDidLoad {
	[super viewDidLoad];
	self.title = @"Sprites Editor";
}

- (void)viewWillAppear:(BOOL)animated {
	[super viewWillAppear:animated];
	[self.tableView reloadData];
}

- (NSInteger)tableView:(UITableView*)tableView numberOfRowsInSection:(NSInteger)section {
	return _config ? static_cast<NSInteger>(_config->sprites.size()) : 0;
}

- (UITableViewCell*)tableView:(UITableView*)tableView cellForRowAtIndexPath:(NSIndexPath*)indexPath {
	UITableViewCell* cell = [tableView dequeueReusableCellWithIdentifier:@"SpCell"];
	if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"SpCell"];
	const auto& sp = _config->sprites[indexPath.row];
	cell.textLabel.text = [NSString stringWithUTF8String:sp.name.c_str()] ?: @"Sprite";
	cell.detailTextLabel.text = [NSString stringWithFormat:@"Src(%d,%d,%d,%d) -> Dest(%d,%d,%d,%d)", sp.sx, sp.sy, sp.sw, sp.sh, sp.dx, sp.dy, sp.dw, sp.dh];
	cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
	return cell;
}

- (void)tableView:(UITableView*)tableView didSelectRowAtIndexPath:(NSIndexPath*)indexPath {
	[tableView deselectRowAtIndexPath:indexPath animated:YES];
	CasioModelSpriteDetailViewController* vc = [[CasioModelSpriteDetailViewController alloc]
	    initWithSprite:&_config->sprites[indexPath.row]
	         imagePath:_model.interfaceImagePath
	          onChange:_onChange];
	[self.navigationController pushViewController:vc animated:YES];
}
@end

@interface CasioModelStatusViewController : UITableViewController
- (instancetype)initWithConfig:(casioemu::ios::NativeModelAdvancedConfig*)config onChange:(void (^)(void))onChange;
@end

@implementation CasioModelStatusViewController {
	casioemu::ios::NativeModelAdvancedConfig* _config;
	void (^_onChange)(void);
}

- (instancetype)initWithConfig:(casioemu::ios::NativeModelAdvancedConfig*)config onChange:(void (^)(void))onChange {
	self = [super initWithStyle:UITableViewStyleInsetGrouped];
	if (self) {
		_config = config;
		_onChange = [onChange copy];
	}
	return self;
}

- (void)viewDidLoad {
	[super viewDidLoad];
	self.title = @"Status Sprite Indexes";
}

- (NSInteger)tableView:(UITableView*)tableView numberOfRowsInSection:(NSInteger)section {
	return _config ? static_cast<NSInteger>(_config->statusIndexes.size()) : 0;
}

- (UITableViewCell*)tableView:(UITableView*)tableView cellForRowAtIndexPath:(NSIndexPath*)indexPath {
	UITableViewCell* cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
	cell.selectionStyle = UITableViewCellSelectionStyleNone;
	const auto& st = _config->statusIndexes[indexPath.row];
	cell.textLabel.text = [NSString stringWithUTF8String:st.name.c_str()] ?: @"Status";
	UIStepper* stepper = [[UIStepper alloc] init];
	stepper.minimumValue = 0;
	stepper.maximumValue = 255;
	stepper.value = st.index;
	stepper.tag = indexPath.row;
	[stepper addTarget:self action:@selector(onStepperChanged:) forControlEvents:UIControlEventValueChanged];
	UILabel* valLbl = [[UILabel alloc] init];
	valLbl.text = [NSString stringWithFormat:@"%d", st.index];
	valLbl.font = [UIFont monospacedSystemFontOfSize:14.0 weight:UIFontWeightSemibold];
	valLbl.translatesAutoresizingMaskIntoConstraints = NO;
	stepper.translatesAutoresizingMaskIntoConstraints = NO;
	[cell.contentView addSubview:valLbl];
	[cell.contentView addSubview:stepper];
	[NSLayoutConstraint activateConstraints:@[
		[stepper.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16.0],
		[stepper.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
		[valLbl.trailingAnchor constraintEqualToAnchor:stepper.leadingAnchor constant:-10.0],
		[valLbl.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor]
	]];
	return cell;
}

- (void)onStepperChanged:(UIStepper*)sender {
	if (!_config || sender.tag < 0 || sender.tag >= static_cast<NSInteger>(_config->statusIndexes.size())) return;
	_config->statusIndexes[sender.tag].index = static_cast<int>(sender.value);
	[self.tableView reloadRowsAtIndexPaths:@[[NSIndexPath indexPathForRow:sender.tag inSection:0]] withRowAnimation:UITableViewRowAnimationNone];
	if (_onChange) _onChange();
}
@end

@interface CasioModelEditViewController : UITableViewController
- (instancetype)initWithModel:(const casioemu::ios::NativeModelEntry&)model onSaved:(void (^)(void))onSaved;
@end

@implementation CasioModelEditViewController {
	casioemu::ios::NativeModelEntry _model;
	casioemu::ios::NativeModelAdvancedConfig _adv;
	BOOL _hasAdv;
	BOOL _showAdvanced;
	UITextField* _nameField;
	UITextField* _clockField;
	UISwitch* _realHwSwitch;
	UISwitch* _sampleRomSwitch;
	UISwitch* _newScreenSwitch;
	UISwitch* _legacyKoSwitch;
	UITextField* _ifaceField;
	UITextField* _romField;
	UITextField* _flashField;
	UISlider* _csrSlider;
	UILabel* _csrLabel;
	UISlider* _pdSlider;
	UILabel* _pdLabel;
	UIColorWell* _inkColorWell;
	void (^_onSaved)(void);
}

- (instancetype)initWithModel:(const casioemu::ios::NativeModelEntry&)model onSaved:(void (^)(void))onSaved {
	self = [super initWithStyle:UITableViewStyleInsetGrouped];
	if (self) {
		_model = model;
		_onSaved = [onSaved copy];
		_hasAdv = NO;
		_showAdvanced = NO;
		if (casioemu::ios::g_browserCallbacks.getModelAdvancedConfig) {
			_hasAdv = casioemu::ios::g_browserCallbacks.getModelAdvancedConfig(_model.path, _adv);
		}
	}
	return self;
}

- (UITextField*)makeTextField:(const std::string&)val placeholder:(NSString*)ph {
	UITextField* tf = [[UITextField alloc] init];
	tf.translatesAutoresizingMaskIntoConstraints = NO;
	tf.text = [NSString stringWithUTF8String:val.c_str()] ?: @"";
	tf.placeholder = ph;
	tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
	tf.autocorrectionType = UITextAutocorrectionTypeNo;
	tf.clearButtonMode = UITextFieldViewModeWhileEditing;
	return tf;
}

- (void)viewDidLoad {
	[super viewDidLoad];
	self.title = LocalizedSheetString(nullptr, "Edit Model", "Sửa máy tính", "编辑机型", "モデル編集", "모델 편집", "Редактировать", "Modifier", "Modell bearbeiten", "Editar modelo");
	self.tableView.rowHeight = 44.0;
	self.tableView.estimatedRowHeight = 44.0;
	self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;

	_nameField = [self makeTextField:_model.name placeholder:@"Model Name"];
	_nameField.autocapitalizationType = UITextAutocapitalizationTypeSentences;
	_nameField.returnKeyType = UIReturnKeyDone;

	_clockField = [[UITextField alloc] init];
	_clockField.translatesAutoresizingMaskIntoConstraints = NO;
	_clockField.text = (!_model.clockOverrideHz.empty() && _model.clockOverrideHz != "0")
	    ? ([NSString stringWithUTF8String:_model.clockOverrideHz.c_str()] ?: @"")
	    : @"";
	_clockField.placeholder = LocalizedSheetString(nullptr, "Clock Hz (0 = Default)", "Xung nhịp Hz (0 = Mặc định)", "时钟频率 Hz（0 = 默认）", "クロック Hz (0 = デフォルト)", "클럭 Hz (0 = 기본값)", "Частота Гц (0 = по умолч.)", "Horloge Hz (0 = Défaut)", "Takt Hz (0 = Standard)", "Reloj Hz (0 = Predet.)");
	_clockField.keyboardType = UIKeyboardTypeNumberPad;
	_clockField.clearButtonMode = UITextFieldViewModeWhileEditing;

	_realHwSwitch = [[UISwitch alloc] init];
	_realHwSwitch.on = _model.realhw;
	_sampleRomSwitch = [[UISwitch alloc] init];
	_sampleRomSwitch.on = _model.isSampleRom;
	_newScreenSwitch = [[UISwitch alloc] init];
	_newScreenSwitch.on = _model.enableNewScreen;
	_legacyKoSwitch = [[UISwitch alloc] init];
	_legacyKoSwitch.on = _model.legacyKo;

	_ifaceField = [self makeTextField:_adv.interfacePath placeholder:@"face.png / face.svg"];
	_romField = [self makeTextField:_adv.romPath placeholder:@"rom.bin"];
	_flashField = [self makeTextField:_adv.flashPath placeholder:@"spif.bin (optional)"];

	_csrSlider = [[UISlider alloc] init];
	_csrSlider.minimumValue = 0.0f;
	_csrSlider.maximumValue = 15.0f;
	_csrSlider.value = static_cast<float>(_adv.csrMask & 0xF);
	_csrSlider.translatesAutoresizingMaskIntoConstraints = NO;
	[_csrSlider addTarget:self action:@selector(onCsrChanged:) forControlEvents:UIControlEventValueChanged];
	_csrLabel = [[UILabel alloc] init];
	_csrLabel.font = [UIFont monospacedSystemFontOfSize:14.0 weight:UIFontWeightSemibold];
	_csrLabel.text = [NSString stringWithFormat:@"0x%X", _adv.csrMask & 0xF];
	_csrLabel.translatesAutoresizingMaskIntoConstraints = NO;

	_pdSlider = [[UISlider alloc] init];
	_pdSlider.minimumValue = 0.0f;
	_pdSlider.maximumValue = 15.0f;
	_pdSlider.value = static_cast<float>(_adv.pdValue & 0xF);
	_pdSlider.translatesAutoresizingMaskIntoConstraints = NO;
	[_pdSlider addTarget:self action:@selector(onPdChanged:) forControlEvents:UIControlEventValueChanged];
	_pdLabel = [[UILabel alloc] init];
	_pdLabel.font = [UIFont monospacedSystemFontOfSize:14.0 weight:UIFontWeightSemibold];
	_pdLabel.text = [NSString stringWithFormat:@"0x%X", _adv.pdValue & 0xF];
	_pdLabel.translatesAutoresizingMaskIntoConstraints = NO;

	_inkColorWell = [[UIColorWell alloc] init];
	_inkColorWell.supportsAlpha = NO;
	_inkColorWell.selectedColor = [UIColor colorWithRed:_adv.inkR / 255.0 green:_adv.inkG / 255.0 blue:_adv.inkB / 255.0 alpha:1.0];

	NSString* cancelTitle = LocalizedSheetString(nullptr, "Cancel", "Hủy", "取消", "キャンセル", "취소", "Отмена", "Annuler", "Abbrechen", "Cancelar");
	NSString* saveTitle = LocalizedSheetString(nullptr, "Save", "Lưu", "保存", "保存", "저장", "Сохранить", "Enregistrer", "Speichern", "Guardar");
	self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:cancelTitle style:UIBarButtonItemStylePlain target:self action:@selector(onCancel)];
	self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:saveTitle style:UIBarButtonItemStyleDone target:self action:@selector(onSave)];
}

- (void)onCsrChanged:(UISlider*)sender {
	int v = static_cast<int>(lroundf(sender.value));
	sender.value = static_cast<float>(v);
	_adv.csrMask = static_cast<unsigned short>(v & 0xF);
	_csrLabel.text = [NSString stringWithFormat:@"0x%X", _adv.csrMask];
}

- (void)onPdChanged:(UISlider*)sender {
	int v = static_cast<int>(lroundf(sender.value));
	sender.value = static_cast<float>(v);
	_adv.pdValue = static_cast<unsigned char>(v & 0xF);
	_pdLabel.text = [NSString stringWithFormat:@"0x%X", _adv.pdValue];
}

- (BOOL)isEsHardware {
	return _adv.hardwareId == 3;
}

- (NSString*)hardwareNameForId:(unsigned short)hwId {
	switch (hwId) {
		case 3: return @"ES(P)";
		case 4: return @"CWX";
		case 5: return @"CWII";
		case 6: return @"Fx5800p";
		case 7: return @"TI MathPrint";
		case 8: return @"SolarII";
		case 9: return @"EPS6800";
		case 10: return @"EPS6009";
		case 11: return @"EPS9500";
		case 12: return @"EPS6800_W192";
		case 13: return @"TI MultiView";
		default: return @"ES(P)";
	}
}

- (void)onCancel {
	[self dismissViewControllerAnimated:YES completion:nil];
}

- (void)onSave {
	[self.view endEditing:YES];
	NSString* newName = [_nameField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
	if (newName.length == 0) return;
	NSString* clockStr = [_clockField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
	std::string clockHz = (clockStr.length > 0) ? std::string([clockStr UTF8String]) : "";
	std::string err;
	if (casioemu::ios::g_browserCallbacks.editModel) {
		BOOL ok = casioemu::ios::g_browserCallbacks.editModel(
		    _model.path,
		    std::string([newName UTF8String]),
		    _realHwSwitch.isOn,
		    _sampleRomSwitch.isOn,
		    _newScreenSwitch.isOn,
		    _legacyKoSwitch.isOn,
		    clockHz,
		    err);
		if (!ok) {
			UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Error"
			                                                               message:[NSString stringWithUTF8String:err.c_str()] ?: @"Failed to save"
			                                                        preferredStyle:UIAlertControllerStyleAlert];
			[alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
			[self presentViewController:alert animated:YES completion:nil];
			return;
		}
	}
	if (_hasAdv && casioemu::ios::g_browserCallbacks.saveModelAdvancedConfig) {
		_adv.interfacePath = std::string([(_ifaceField.text ?: @"") UTF8String]);
		_adv.romPath = std::string([(_romField.text ?: @"") UTF8String]);
		_adv.flashPath = std::string([(_flashField.text ?: @"") UTF8String]);
		CGFloat r = 0, g = 0, b = 0, a = 1;
		if (_inkColorWell.selectedColor && [_inkColorWell.selectedColor getRed:&r green:&g blue:&b alpha:&a]) {
			_adv.inkR = static_cast<unsigned char>(std::clamp(static_cast<int>(lround(r * 255.0)), 0, 255));
			_adv.inkG = static_cast<unsigned char>(std::clamp(static_cast<int>(lround(g * 255.0)), 0, 255));
			_adv.inkB = static_cast<unsigned char>(std::clamp(static_cast<int>(lround(b * 255.0)), 0, 255));
		}
		BOOL okAdv = casioemu::ios::g_browserCallbacks.saveModelAdvancedConfig(_model.path, _adv, err);
		if (!okAdv) {
			UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Error"
			                                                               message:[NSString stringWithUTF8String:err.c_str()] ?: @"Failed to save advanced config"
			                                                        preferredStyle:UIAlertControllerStyleAlert];
			[alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
			[self presentViewController:alert animated:YES completion:nil];
			return;
		}
	}
	[self dismissViewControllerAnimated:YES completion:^{
		if (_onSaved) _onSaved();
	}];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView*)tableView { return _hasAdv ? 4 : 3; }

- (NSString*)tableView:(UITableView*)tableView titleForHeaderInSection:(NSInteger)section {
	if (section == 0)
		return LocalizedSheetString(nullptr, "Name", "Tên", "名称", "名前", "이름", "Название", "Nom", "Name", "Nombre");
	if (section == 1)
		return LocalizedSheetString(nullptr, "Clock Speed Override (Hz)", "Ép xung (Hz)", "时钟频率覆盖 (Hz)", "クロック周波数 (Hz)", "클럭 속도 오버라이드 (Hz)", "Частота (Гц)", "Fréquence d'horloge (Hz)", "Taktrate (Hz)", "Velocidad de reloj (Hz)");
	if (section == 2)
		return LocalizedSheetString(nullptr, "Options", "Tùy chọn", "选项", "オプション", "옵션", "Параметры", "Options", "Optionen", "Opciones");
	return @"Advanced";
}

- (NSString*)tableView:(UITableView*)tableView titleForFooterInSection:(NSInteger)section {
	if (section == 1)
		return LocalizedSheetString(nullptr, "Leave empty or 0 to use the hardware default clock.", "Để trống hoặc 0 để dùng xung nhịp mặc định.", "留空或填 0 将使用默认硬件时钟。", "空欄または 0 でデフォルトクロックを使用します。", "비워 두거나 0이면 기본 클럭을 사용합니다.", "Оставьте пустым или 0 для частоты по умолчанию.", "Laissez vide ou 0 pour la fréquence par défaut.", "Leer lassen oder 0 für Standardtakt.", "Déjalo vacío o 0 para usar el reloj predeterminado.");
	return nil;
}

- (NSInteger)tableView:(UITableView*)tableView numberOfRowsInSection:(NSInteger)section {
	if (section == 0 || section == 1) return 1;
	if (section == 2) return 3;
	if (!_showAdvanced) return 1;
	return [self isEsHardware] ? 11 : 10;
}

- (NSInteger)advancedLogicalRow:(NSInteger)row {
	// row 0 = expand/collapse header, 1..3 = paths, 4 = CSR, 5 = PD (ES only), then Hardware, Modern Status Bar, Ink Color
	if (![self isEsHardware] && row >= 5) return row + 1;
	return row;
}

- (void)embedField:(UITextField*)tf label:(NSString*)lbl inCell:(UITableViewCell*)cell {
	UILabel* title = [[UILabel alloc] init];
	title.text = lbl;
	title.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];
	title.textColor = [UIColor secondaryLabelColor];
	title.translatesAutoresizingMaskIntoConstraints = NO;
	[title setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
	[tf removeFromSuperview];
	[cell.contentView addSubview:title];
	[cell.contentView addSubview:tf];
	[NSLayoutConstraint activateConstraints:@[
		[title.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16.0],
		[title.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
		[tf.leadingAnchor constraintEqualToAnchor:title.trailingAnchor constant:10.0],
		[tf.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16.0],
		[tf.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor],
		[tf.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor]
	]];
}

- (void)embedSlider:(UISlider*)slider valueLabel:(UILabel*)valLbl title:(NSString*)titleStr inCell:(UITableViewCell*)cell {
	UILabel* title = [[UILabel alloc] init];
	title.text = titleStr;
	title.font = [UIFont systemFontOfSize:15.0];
	title.translatesAutoresizingMaskIntoConstraints = NO;
	[title setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
	[slider removeFromSuperview];
	[valLbl removeFromSuperview];
	[cell.contentView addSubview:title];
	[cell.contentView addSubview:slider];
	[cell.contentView addSubview:valLbl];
	[NSLayoutConstraint activateConstraints:@[
		[title.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16.0],
		[title.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
		[slider.leadingAnchor constraintEqualToAnchor:title.trailingAnchor constant:12.0],
		[slider.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
		[valLbl.leadingAnchor constraintEqualToAnchor:slider.trailingAnchor constant:10.0],
		[valLbl.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16.0],
		[valLbl.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
		[valLbl.widthAnchor constraintEqualToConstant:36.0]
	]];
}

- (UITableViewCell*)tableView:(UITableView*)tableView cellForRowAtIndexPath:(NSIndexPath*)indexPath {
	UITableViewCell* cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
	cell.selectionStyle = UITableViewCellSelectionStyleNone;
	if (indexPath.section == 0) {
		[_nameField removeFromSuperview];
		[cell.contentView addSubview:_nameField];
		[NSLayoutConstraint activateConstraints:@[
			[_nameField.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16.0],
			[_nameField.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16.0],
			[_nameField.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor],
			[_nameField.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor]
		]];
	} else if (indexPath.section == 1) {
		[_clockField removeFromSuperview];
		[cell.contentView addSubview:_clockField];
		[NSLayoutConstraint activateConstraints:@[
			[_clockField.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16.0],
			[_clockField.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16.0],
			[_clockField.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor],
			[_clockField.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor]
		]];
	} else if (indexPath.section == 2) {
		if (indexPath.row == 0) {
			cell.textLabel.text = LocalizedSheetString(nullptr, "Real Hardware", "Máy thật", "真机 ROM", "実機 ROM", "실기 ROM", "Реальное железо", "Matériel réel", "Echte Hardware", "Hardware real");
			cell.accessoryView = _realHwSwitch;
		} else if (indexPath.row == 1) {
			cell.textLabel.text = @"Sample ROM";
			cell.accessoryView = _sampleRomSwitch;
		} else {
			cell.textLabel.text = @"Legacy KO";
			cell.accessoryView = _legacyKoSwitch;
		}
	} else {
		NSInteger lrow = [self advancedLogicalRow:indexPath.row];
		if (lrow == 0) {
			cell.selectionStyle = UITableViewCellSelectionStyleDefault;
			cell.textLabel.text = _showAdvanced ? @"Hide Advanced Settings" : @"Show Advanced Settings";
			cell.textLabel.textColor = [UIColor systemBlueColor];
			cell.accessoryView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:(_showAdvanced ? @"chevron.down" : @"chevron.right")]];
		} else if (lrow == 1) {
			[self embedField:_ifaceField label:@"Interface" inCell:cell];
		} else if (lrow == 2) {
			[self embedField:_romField label:@"ROM" inCell:cell];
		} else if (lrow == 3) {
			[self embedField:_flashField label:@"Flash" inCell:cell];
		} else if (lrow == 4) {
			[self embedSlider:_csrSlider valueLabel:_csrLabel title:@"CSR Mask" inCell:cell];
		} else if (lrow == 5) {
			[self embedSlider:_pdSlider valueLabel:_pdLabel title:@"PD Value" inCell:cell];
		} else if (lrow == 6) {
			cell.textLabel.text = @"Hardware Type";
			UIButton* hwBtn = MakeNativeDropdownButton([self hardwareNameForId:_adv.hardwareId]);
			NSMutableArray<UIAction*>* actions = [NSMutableArray array];
			__weak CasioModelEditViewController* weakSelf = self;
			for (unsigned short hid = 3; hid <= 13; ++hid) {
				UIAction* act = [UIAction actionWithTitle:[self hardwareNameForId:hid] image:nil identifier:nil handler:^(UIAction* a) {
					CasioModelEditViewController* strongSelf = weakSelf;
					if (!strongSelf) return;
					strongSelf->_adv.hardwareId = hid;
					[strongSelf.tableView reloadSections:[NSIndexSet indexSetWithIndex:3] withRowAnimation:UITableViewRowAnimationAutomatic];
				}];
				if (_adv.hardwareId == hid) act.state = UIMenuElementStateOn;
				[actions addObject:act];
			}
			hwBtn.menu = [UIMenu menuWithTitle:@"" children:actions];
			hwBtn.showsMenuAsPrimaryAction = YES;
			cell.accessoryView = hwBtn;
		} else if (lrow == 7) {
			cell.textLabel.text = @"Modern Status Bar Rendering";
			cell.accessoryView = _newScreenSwitch;
		} else if (lrow == 8) {
			cell.textLabel.text = @"Screen Foreground Color";
			[_inkColorWell removeFromSuperview];
			_inkColorWell.translatesAutoresizingMaskIntoConstraints = NO;
			[cell.contentView addSubview:_inkColorWell];
			[NSLayoutConstraint activateConstraints:@[
				[_inkColorWell.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16.0],
				[_inkColorWell.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
				[_inkColorWell.widthAnchor constraintEqualToConstant:32.0],
				[_inkColorWell.heightAnchor constraintEqualToConstant:32.0]
			]];
		} else if (lrow == 9) {
			cell.selectionStyle = UITableViewCellSelectionStyleDefault;
			cell.textLabel.text = [NSString stringWithFormat:@"Button Editor (%zu)", _adv.buttons.size()];
			cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
		} else {
			cell.selectionStyle = UITableViewCellSelectionStyleDefault;
			cell.textLabel.text = _adv.isBoardModel
			    ? [NSString stringWithFormat:@"Status Sprite Indexes (%zu)", _adv.statusIndexes.size()]
			    : [NSString stringWithFormat:@"Sprites Editor (%zu)", _adv.sprites.size()];
			cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
		}
	}
	return cell;
}

- (void)tableView:(UITableView*)tableView didSelectRowAtIndexPath:(NSIndexPath*)indexPath {
	[tableView deselectRowAtIndexPath:indexPath animated:YES];
	if (indexPath.section != 3) return;
	NSInteger lrow = [self advancedLogicalRow:indexPath.row];
	if (lrow == 0) {
		_showAdvanced = !_showAdvanced;
		[tableView reloadSections:[NSIndexSet indexSetWithIndex:3] withRowAnimation:UITableViewRowAnimationAutomatic];
	} else if (lrow == 9) {
		__weak CasioModelEditViewController* weakSelf = self;
		CasioModelButtonsViewController* vc = [[CasioModelButtonsViewController alloc]
		    initWithModel:_model
		           config:&_adv
		         onChange:^{
			         CasioModelEditViewController* s2 = weakSelf;
			         if (s2) [s2.tableView reloadData];
		         }];
		[self.navigationController pushViewController:vc animated:YES];
	} else if (lrow == 10) {
		__weak CasioModelEditViewController* weakSelf = self;
		void (^refresh)(void) = ^{
			CasioModelEditViewController* s2 = weakSelf;
			if (s2) [s2.tableView reloadData];
		};
		if (_adv.isBoardModel) {
			CasioModelStatusViewController* vc = [[CasioModelStatusViewController alloc] initWithConfig:&_adv onChange:refresh];
			[self.navigationController pushViewController:vc animated:YES];
		} else {
			CasioModelSpritesViewController* vc = [[CasioModelSpritesViewController alloc] initWithModel:_model config:&_adv onChange:refresh];
			[self.navigationController pushViewController:vc animated:YES];
		}
	}
}

@end

@interface CasioModelExportViewController : UITableViewController
- (instancetype)initWithModel:(const casioemu::ios::NativeModelEntry&)model;
@end

@implementation CasioModelExportViewController {
	casioemu::ios::NativeModelEntry _model;
	UISwitch* _noEncryptSwitch;
	UITextField* _passwordField;
}

- (instancetype)initWithModel:(const casioemu::ios::NativeModelEntry&)model {
	self = [super initWithStyle:UITableViewStyleInsetGrouped];
	if (self) {
		_model = model;
	}
	return self;
}

- (void)viewDidLoad {
	[super viewDidLoad];
	self.title = LocalizedSheetString(nullptr, "Export Package", "Xuất gói ROM", "导出机型包", "パッケージを書き出す", "패키지 내보내기", "Экспорт пакета", "Exporter le paquet", "Paket exportieren", "Exportar paquete");
	self.tableView.rowHeight = 44.0;
	self.tableView.estimatedRowHeight = 44.0;
	NSString* cancelTitle = LocalizedSheetString(nullptr, "Cancel", "Hủy", "取消", "キャンセル", "취소", "Отмена", "Annuler", "Abbrechen", "Cancelar");
	NSString* exportTitle = LocalizedSheetString(nullptr, "Export", "Xuất", "导出", "書き出す", "내보내기", "Экспорт", "Exporter", "Exportieren", "Exportar");
	self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:cancelTitle style:UIBarButtonItemStylePlain target:self action:@selector(onCancel)];
	self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:exportTitle style:UIBarButtonItemStyleDone target:self action:@selector(onExport)];
}

- (void)onCancel {
	[self dismissViewControllerAnimated:YES completion:nil];
}

- (void)onToggleNoEncrypt:(UISwitch*)sender {
	_passwordField.enabled = !sender.isOn;
	_passwordField.alpha = sender.isOn ? 0.4 : 1.0;
}

- (void)onExport {
	BOOL useEncryption = !_noEncryptSwitch.isOn;
	std::string pwd = (_passwordField.text && _passwordField.text.length > 0) ? std::string([_passwordField.text UTF8String]) : "";
	std::string outPath, err;
	BOOL ok = NO;
	if (casioemu::ios::g_browserCallbacks.exportModel) {
		ok = casioemu::ios::g_browserCallbacks.exportModel(_model.path, useEncryption, pwd, outPath, err);
	}
	if (!ok) {
		UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Export Error"
		                                                               message:[NSString stringWithUTF8String:err.c_str()] ?: @"Failed to export"
		                                                        preferredStyle:UIAlertControllerStyleAlert];
		[alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
		[self presentViewController:alert animated:YES completion:nil];
		return;
	}
	[self dismissViewControllerAnimated:YES completion:^{
		casioemu::ios::ShareFile(outPath);
	}];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView*)tableView { return 1; }

- (NSString*)tableView:(UITableView*)tableView titleForFooterInSection:(NSInteger)section {
	return LocalizedSheetString(nullptr,
	    "Leave password empty to use default key when encryption is enabled.",
	    "Để trống mật khẩu để dùng khóa mặc định khi bật mã hóa.",
	    "启用加密时留空密码将使用默认密钥。",
	    "暗号化が有効な場合、パスワードを空にするとデフォルトキーが使用されます。",
	    "암호화가 켜져 있을 때 비밀번호를 비우면 기본 키가 사용됩니다.",
	    "Оставьте пароль пустым для ключа по умолчанию.",
	    "Laissez vide pour la clé par défaut.",
	    "Leer lassen für Standardschlüssel.",
	    "Déjalo vacío para usar la clave predeterminada.");
}

- (NSInteger)tableView:(UITableView*)tableView numberOfRowsInSection:(NSInteger)section { return 2; }

- (UITableViewCell*)tableView:(UITableView*)tableView cellForRowAtIndexPath:(NSIndexPath*)indexPath {
	UITableViewCell* cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
	cell.selectionStyle = UITableViewCellSelectionStyleNone;
	if (indexPath.row == 0) {
		cell.textLabel.text = LocalizedSheetString(nullptr, "Do Not Use Encryption", "Không mã hóa", "不使用加密", "暗号化しない", "암호화 사용 안 함", "Без шифрования", "Ne pas chiffrer", "Keine Verschlüsselung", "No usar cifrado");
		_noEncryptSwitch = [[UISwitch alloc] init];
		_noEncryptSwitch.on = NO;
		[_noEncryptSwitch addTarget:self action:@selector(onToggleNoEncrypt:) forControlEvents:UIControlEventValueChanged];
		cell.accessoryView = _noEncryptSwitch;
	} else {
		_passwordField = [[UITextField alloc] init];
		_passwordField.translatesAutoresizingMaskIntoConstraints = NO;
		_passwordField.placeholder = LocalizedSheetString(nullptr, "Password (optional)", "Mật khẩu (tùy chọn)", "密码（可选）", "パスワード（任意）", "비밀번호 (선택)", "Пароль (необяз.)", "Mot de passe (optionnel)", "Passwort (optional)", "Contraseña (opcional)");
		_passwordField.secureTextEntry = YES;
		_passwordField.clearButtonMode = UITextFieldViewModeWhileEditing;
		[cell.contentView addSubview:_passwordField];
		[NSLayoutConstraint activateConstraints:@[
			[_passwordField.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16.0],
			[_passwordField.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16.0],
			[_passwordField.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor],
			[_passwordField.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor]
		]];
	}
	return cell;
}

@end


@interface CasioOnlineModelsViewController : UITableViewController <UISearchResultsUpdating>
- (void)reloadOnlineState;
@end

@implementation CasioOnlineModelsViewController {
	casioemu::ios::NativeOnlineState _state;
	std::vector<casioemu::ios::NativeOnlineModel> _filtered;
	UISearchController* _searchController;
	UITextField* _apiField;
	UITextField* _keyIdField;
	UITextField* _keyB64Field;
	UITextField* _serverKeyIdField;
	UITextField* _serverPubKeyField;
}

- (instancetype)init {
	self = [super initWithStyle:UITableViewStyleInsetGrouped];
	return self;
}

- (void)viewDidLoad {
	[super viewDidLoad];
	self.title = LocalizedSheetString(nullptr, "Online Models", "Máy tính trực tuyến", "在线机型", "オンラインモデル", "온라인 모델", "Онлайн-модели", "Modèles en ligne", "Online-Modelle", "Modelos en línea");
	self.tableView.rowHeight = UITableViewAutomaticDimension;
	self.tableView.estimatedRowHeight = 52.0;

	_searchController = [[UISearchController alloc] initWithSearchResultsController:nil];
	_searchController.searchResultsUpdater = self;
	_searchController.obscuresBackgroundDuringPresentation = NO;
	self.navigationItem.searchController = _searchController;
	self.definesPresentationContext = YES;

	_apiField = [[UITextField alloc] init];
	_apiField.translatesAutoresizingMaskIntoConstraints = NO;
	_apiField.placeholder = @"https://...";
	_apiField.autocapitalizationType = UITextAutocapitalizationTypeNone;
	_apiField.autocorrectionType = UITextAutocorrectionTypeNo;
	_apiField.keyboardType = UIKeyboardTypeURL;
	_apiField.clearButtonMode = UITextFieldViewModeWhileEditing;

	_keyIdField = [[UITextField alloc] init];
	_keyIdField.translatesAutoresizingMaskIntoConstraints = NO;
	_keyIdField.placeholder = @"CASIOEMU_ONLINE_BUILD_KEY_ID";
	_keyIdField.autocapitalizationType = UITextAutocapitalizationTypeNone;
	_keyIdField.autocorrectionType = UITextAutocorrectionTypeNo;
	_keyIdField.clearButtonMode = UITextFieldViewModeWhileEditing;

	_keyB64Field = [[UITextField alloc] init];
	_keyB64Field.translatesAutoresizingMaskIntoConstraints = NO;
	_keyB64Field.placeholder = @"CASIOEMU_ONLINE_BUILD_KEY_B64";
	_keyB64Field.autocapitalizationType = UITextAutocapitalizationTypeNone;
	_keyB64Field.autocorrectionType = UITextAutocorrectionTypeNo;
	_keyB64Field.clearButtonMode = UITextFieldViewModeWhileEditing;

	_serverKeyIdField = [[UITextField alloc] init];
	_serverKeyIdField.translatesAutoresizingMaskIntoConstraints = NO;
	_serverKeyIdField.placeholder = @"CASIOEMU_ONLINE_SERVER_KEY_ID";
	_serverKeyIdField.autocapitalizationType = UITextAutocapitalizationTypeNone;
	_serverKeyIdField.autocorrectionType = UITextAutocorrectionTypeNo;
	_serverKeyIdField.clearButtonMode = UITextFieldViewModeWhileEditing;

	_serverPubKeyField = [[UITextField alloc] init];
	_serverPubKeyField.translatesAutoresizingMaskIntoConstraints = NO;
	_serverPubKeyField.placeholder = @"CASIOEMU_ONLINE_SERVER_PUBLIC_KEY_B64";
	_serverPubKeyField.autocapitalizationType = UITextAutocapitalizationTypeNone;
	_serverPubKeyField.autocorrectionType = UITextAutocorrectionTypeNo;
	_serverPubKeyField.clearButtonMode = UITextFieldViewModeWhileEditing;

	NSUserDefaults* defs = [NSUserDefaults standardUserDefaults];
	_keyIdField.text = [defs stringForKey:@"CasioOnlineDebugBuildKeyId"] ?: @"";
	_keyB64Field.text = [defs stringForKey:@"CasioOnlineDebugBuildKeyB64"] ?: @"";
	_serverKeyIdField.text = [defs stringForKey:@"CasioOnlineDebugServerKeyId"] ?: @"";
	_serverPubKeyField.text = [defs stringForKey:@"CasioOnlineDebugServerPubKeyB64"] ?: @"";

	UIRefreshControl* rc = [[UIRefreshControl alloc] init];
	[rc addTarget:self action:@selector(onRefresh:) forControlEvents:UIControlEventValueChanged];
	self.refreshControl = rc;

	NSString* doneTitle = LocalizedSheetString(nullptr, "Done", "Xong", "完成", "完了", "완료", "Готово", "Terminé", "Fertig", "Listo");
	self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:doneTitle style:UIBarButtonItemStyleDone target:self action:@selector(onDone)];

	[self reloadOnlineState];
	[self syncDebugKeys];
}

- (void)viewDidDisappear:(BOOL)animated {
	[super viewDidDisappear:animated];
	if (self.isBeingDismissed || self.navigationController.isBeingDismissed) {
		if (casioemu::ios::g_onlineNavController == self.navigationController) {
			casioemu::ios::g_onlineNavController = nil;
		}
	}
}

- (void)onDone {
	[self dismissViewControllerAnimated:YES completion:^{
		casioemu::ios::g_onlineNavController = nil;
	}];
}

- (void)syncDebugKeys {
	if (_state.debugApiKeyEnabled && casioemu::ios::g_browserCallbacks.setDebugOnlineKeys) {
		NSString* nsKid = _keyIdField.text ?: @"";
		NSString* nsKb64 = _keyB64Field.text ?: @"";
		NSString* nsSkid = _serverKeyIdField.text ?: @"";
		NSString* nsSpk = _serverPubKeyField.text ?: @"";
		NSUserDefaults* defs = [NSUserDefaults standardUserDefaults];
		[defs setObject:nsKid forKey:@"CasioOnlineDebugBuildKeyId"];
		[defs setObject:nsKb64 forKey:@"CasioOnlineDebugBuildKeyB64"];
		[defs setObject:nsSkid forKey:@"CasioOnlineDebugServerKeyId"];
		[defs setObject:nsSpk forKey:@"CasioOnlineDebugServerPubKeyB64"];
		casioemu::ios::g_browserCallbacks.setDebugOnlineKeys(
		    std::string([nsKid UTF8String]),
		    std::string([nsKb64 UTF8String]),
		    std::string([nsSkid UTF8String]),
		    std::string([nsSpk UTF8String]));
	}
}

- (void)onRefresh:(UIRefreshControl*)sender {
	[self.view endEditing:YES];
	[self syncDebugKeys];
	std::string api = _apiField.text ? std::string([_apiField.text UTF8String]) : "";
	if (casioemu::ios::g_browserCallbacks.onlineRefresh) {
		casioemu::ios::g_browserCallbacks.onlineRefresh(api);
	}
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
		[sender endRefreshing];
	});
}

- (void)reloadOnlineState {
	if (casioemu::ios::g_browserCallbacks.getOnlineState) {
		_state = casioemu::ios::g_browserCallbacks.getOnlineState();
	}
	if (_apiField && (!_apiField.isFirstResponder) && !_state.apiUrl.empty()) {
		_apiField.text = [NSString stringWithUTF8String:_state.apiUrl.c_str()] ?: @"";
	}
	if (_keyIdField && (!_keyIdField.isFirstResponder) && !_state.debugKeyId.empty()) {
		_keyIdField.text = [NSString stringWithUTF8String:_state.debugKeyId.c_str()] ?: @"";
	}
	if (_keyB64Field && (!_keyB64Field.isFirstResponder) && !_state.debugKeyB64.empty()) {
		_keyB64Field.text = [NSString stringWithUTF8String:_state.debugKeyB64.c_str()] ?: @"";
	}
	if (_serverKeyIdField && (!_serverKeyIdField.isFirstResponder) && !_state.debugServerKeyId.empty()) {
		_serverKeyIdField.text = [NSString stringWithUTF8String:_state.debugServerKeyId.c_str()] ?: @"";
	}
	if (_serverPubKeyField && (!_serverPubKeyField.isFirstResponder) && !_state.debugServerPublicKeyB64.empty()) {
		_serverPubKeyField.text = [NSString stringWithUTF8String:_state.debugServerPublicKeyB64.c_str()] ?: @"";
	}
	[self applyFilter];
}

- (void)applyFilter {
	_filtered.clear();
	NSString* q = [_searchController.searchBar.text lowercaseString] ?: @"";
	for (const auto& m : _state.models) {
		if (q.length > 0) {
			NSString* hay = [[NSString stringWithFormat:@"%s %s %s", m.name.c_str(), m.id.c_str(), m.modelType.c_str()] lowercaseString];
			if (![hay containsString:q]) continue;
		}
		_filtered.push_back(m);
	}
	[self.tableView reloadData];
}

- (void)updateSearchResultsForSearchController:(UISearchController*)searchController {
	[self applyFilter];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView*)tableView { return 2; }

- (NSString*)tableView:(UITableView*)tableView titleForHeaderInSection:(NSInteger)section {
	if (section == 0)
		return LocalizedSheetString(nullptr, "Server & Account", "Máy chủ & Tài khoản", "服务器与账号", "サーバーとアカウント", "서버 및 계정", "Сервер и аккаунт", "Serveur et compte", "Server & Konto", "Servidor y cuenta");
	return LocalizedSheetString(nullptr, "Available Models", "Máy tính khả dụng", "可用机型", "利用可能なモデル", "사용 가능한 모델", "Доступные модели", "Modèles disponibles", "Verfügbare Modelle", "Modelos disponibles");
}

- (NSString*)tableView:(UITableView*)tableView titleForFooterInSection:(NSInteger)section {
	if (section == 0 && !_state.status.empty()) {
		return [NSString stringWithUTF8String:_state.status.c_str()];
	}
	return nil;
}

- (NSInteger)tableView:(UITableView*)tableView numberOfRowsInSection:(NSInteger)section {
	if (section == 0) {
		NSInteger base = _state.signedIn ? 3 : 2;
		return _state.debugApiKeyEnabled ? (base + 4) : base;
	}
	return _filtered.empty() ? 1 : static_cast<NSInteger>(_filtered.size());
}

- (UITableViewCell*)tableView:(UITableView*)tableView cellForRowAtIndexPath:(NSIndexPath*)indexPath {
	if (indexPath.section == 0) {
		UITableViewCell* cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
		NSInteger actionStart = _state.debugApiKeyEnabled ? 5 : 1;
		if (indexPath.row == 0) {
			cell.selectionStyle = UITableViewCellSelectionStyleNone;
			[_apiField removeFromSuperview];
			[cell.contentView addSubview:_apiField];
			[NSLayoutConstraint activateConstraints:@[
				[_apiField.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16.0],
				[_apiField.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16.0],
				[_apiField.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:10.0],
				[_apiField.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-10.0]
			]];
		} else if (_state.debugApiKeyEnabled && indexPath.row == 1) {
			cell.selectionStyle = UITableViewCellSelectionStyleNone;
			[_keyIdField removeFromSuperview];
			[cell.contentView addSubview:_keyIdField];
			[NSLayoutConstraint activateConstraints:@[
				[_keyIdField.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16.0],
				[_keyIdField.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16.0],
				[_keyIdField.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:10.0],
				[_keyIdField.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-10.0]
			]];
		} else if (_state.debugApiKeyEnabled && indexPath.row == 2) {
			cell.selectionStyle = UITableViewCellSelectionStyleNone;
			[_keyB64Field removeFromSuperview];
			[cell.contentView addSubview:_keyB64Field];
			[NSLayoutConstraint activateConstraints:@[
				[_keyB64Field.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16.0],
				[_keyB64Field.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16.0],
				[_keyB64Field.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:10.0],
				[_keyB64Field.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-10.0]
			]];
		} else if (_state.debugApiKeyEnabled && indexPath.row == 3) {
			cell.selectionStyle = UITableViewCellSelectionStyleNone;
			[_serverKeyIdField removeFromSuperview];
			[cell.contentView addSubview:_serverKeyIdField];
			[NSLayoutConstraint activateConstraints:@[
				[_serverKeyIdField.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16.0],
				[_serverKeyIdField.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16.0],
				[_serverKeyIdField.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:10.0],
				[_serverKeyIdField.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-10.0]
			]];
		} else if (_state.debugApiKeyEnabled && indexPath.row == 4) {
			cell.selectionStyle = UITableViewCellSelectionStyleNone;
			[_serverPubKeyField removeFromSuperview];
			[cell.contentView addSubview:_serverPubKeyField];
			[NSLayoutConstraint activateConstraints:@[
				[_serverPubKeyField.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16.0],
				[_serverPubKeyField.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16.0],
				[_serverPubKeyField.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:10.0],
				[_serverPubKeyField.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-10.0]
			]];
		} else if (indexPath.row == actionStart) {
			if (_state.signedIn) {
				cell.textLabel.text = LocalizedSheetString(nullptr, "Refresh Models", "Tải lại danh sách", "刷新机型列表", "モデル一覧を更新", "모델 목록 새로고침", "Обновить список", "Actualiser", "Aktualisieren", "Actualizar");
				cell.textLabel.textColor = [UIColor systemBlueColor];
				cell.imageView.image = [UIImage systemImageNamed:@"arrow.clockwise"];
			} else {
				cell.textLabel.text = _state.authorizing
				    ? LocalizedSheetString(nullptr, "Waiting for Browser Sign-In...", "Đang chờ đăng nhập...", "等待浏览器登录...", "ブラウザ認証待機中...", "브라우저 로그인 대기 중...", "Ожидание входа...", "En attente de connexion...", "Warte auf Anmeldung...", "Esperando inicio de sesión...")
				    : LocalizedSheetString(nullptr, "Sign In", "Đăng nhập", "登录", "サインイン", "로그인", "Войти", "Se connecter", "Anmelden", "Iniciar sesión");
				cell.textLabel.textColor = [UIColor systemBlueColor];
				cell.imageView.image = [UIImage systemImageNamed:@"person.crop.circle.badge.checkmark"];
			}
			if (_state.busy) {
				UIActivityIndicatorView* act = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
				[act startAnimating];
				cell.accessoryView = act;
			}
		} else {
			cell.textLabel.text = LocalizedSheetString(nullptr, "Sign Out", "Đăng xuất", "退出登录", "サインアウト", "로그아웃", "Выйти", "Se déconnecter", "Abmelden", "Cerrar sesión");
			cell.textLabel.textColor = [UIColor systemRedColor];
			cell.imageView.image = SafeSystemImage(@"rectangle.portrait.and.arrow.right", @"arrow.uturn.left");
			cell.imageView.tintColor = [UIColor systemRedColor];
		}
		return cell;
	}

	if (_filtered.empty()) {
		UITableViewCell* cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
		cell.selectionStyle = UITableViewCellSelectionStyleNone;
		cell.textLabel.textColor = [UIColor secondaryLabelColor];
		cell.textLabel.text = _state.signedIn
		    ? LocalizedSheetString(nullptr, "No online models loaded.", "Không có máy tính nào.", "未加载到在线机型。", "オンラインモデルがありません。", "온라인 모델이 없습니다.", "Нет доступных моделей.", "Aucun modèle.", "Keine Online-Modelle.", "No hay modelos.")
		    : LocalizedSheetString(nullptr, "Sign in to browse online models.", "Đăng nhập để xem máy tính trực tuyến.", "请先登录以浏览在线机型。", "サインインしてオンラインモデルを表示します。", "온라인 모델을 보려면 로그인하세요.", "Войдите, чтобы увидеть модели.", "Connectez-vous pour voir les modèles.", "Anmelden, um Modelle zu sehen.", "Inicia sesión para ver los modelos.");
		return cell;
	}

	static NSString* cellId = @"CasioOnlineModelCell";
	UITableViewCell* cell = [tableView dequeueReusableCellWithIdentifier:cellId];
	if (!cell) {
		cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:cellId];
	}
	const auto& m = _filtered[indexPath.row];
	cell.textLabel.text = [NSString stringWithUTF8String:m.name.c_str()] ?: @"Model";
	cell.detailTextLabel.text = [NSString stringWithFormat:@"%s • %s • %@", m.id.c_str(), m.modelType.c_str(), m.realHardware ? @"Real HW" : @"Emu"];
	cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
	cell.imageView.image = [UIImage systemImageNamed:@"icloud.and.arrow.down"];
	cell.imageView.tintColor = [UIColor systemBlueColor];
	cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
	return cell;
}

- (void)tableView:(UITableView*)tableView didSelectRowAtIndexPath:(NSIndexPath*)indexPath {
	[tableView deselectRowAtIndexPath:indexPath animated:YES];
	[self.view endEditing:YES];
	std::string api = _apiField.text ? std::string([_apiField.text UTF8String]) : "";
	[self syncDebugKeys];
	if (indexPath.section == 0) {
		NSInteger actionStart = _state.debugApiKeyEnabled ? 5 : 1;
		if (indexPath.row == actionStart) {
			if (_state.signedIn) {
				if (casioemu::ios::g_browserCallbacks.onlineRefresh) {
					casioemu::ios::g_browserCallbacks.onlineRefresh(api);
				}
			} else if (!_state.busy) {
				if (casioemu::ios::g_browserCallbacks.onlineLogin) {
					casioemu::ios::g_browserCallbacks.onlineLogin(api);
				}
			}
		} else if (indexPath.row == actionStart + 1 && _state.signedIn) {
			if (casioemu::ios::g_browserCallbacks.onlineLogout) {
				casioemu::ios::g_browserCallbacks.onlineLogout();
			}
		}
		return;
	}
	if (_filtered.empty() || _state.busy) return;
	const std::string modelId = _filtered[indexPath.row].id;
	if (casioemu::ios::g_browserCallbacks.onlineDownload) {
		casioemu::ios::g_browserCallbacks.onlineDownload(modelId);
	}
}

@end

@interface CasioModelBrowserViewController : UITableViewController <UISearchResultsUpdating>
- (void)reloadModelList;
@end

@implementation CasioModelBrowserViewController {
	std::vector<casioemu::ios::NativeModelEntry> _allModels;
	std::vector<casioemu::ios::NativeModelEntry> _recentModels;
	std::vector<casioemu::ios::NativeModelEntry> _filteredModels;
	UISearchController* _searchController;
	UISegmentedControl* _filterSegment;
	UILabel* _emptyLabel;
	BOOL _checkedCopyright;
}

- (instancetype)init {
	self = [super initWithStyle:UITableViewStyleInsetGrouped];
	return self;
}

- (void)viewDidLoad {
	[super viewDidLoad];
	self.navigationController.navigationBar.prefersLargeTitles = YES;
	self.tableView.rowHeight = 60.0;
	self.tableView.estimatedRowHeight = 60.0;

	_searchController = [[UISearchController alloc] initWithSearchResultsController:nil];
	_searchController.searchResultsUpdater = self;
	_searchController.obscuresBackgroundDuringPresentation = NO;
	self.navigationItem.searchController = _searchController;
	self.navigationItem.hidesSearchBarWhenScrolling = NO;
	self.definesPresentationContext = YES;

	UIRefreshControl* refresh = [[UIRefreshControl alloc] init];
	[refresh addTarget:self action:@selector(onPullRefresh:) forControlEvents:UIControlEventValueChanged];
	self.refreshControl = refresh;

	_filterSegment = [[UISegmentedControl alloc] initWithItems:@[@"All", @"Real HW", @"Emu"]];
	_filterSegment.selectedSegmentIndex = 0;
	[_filterSegment addTarget:self action:@selector(onFilterChanged:) forControlEvents:UIControlEventValueChanged];
	UIView* headerWrap = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, 48)];
	_filterSegment.translatesAutoresizingMaskIntoConstraints = NO;
	[headerWrap addSubview:_filterSegment];
	[NSLayoutConstraint activateConstraints:@[
		[_filterSegment.leadingAnchor constraintEqualToAnchor:headerWrap.leadingAnchor constant:16.0],
		[_filterSegment.trailingAnchor constraintEqualToAnchor:headerWrap.trailingAnchor constant:-16.0],
		[_filterSegment.centerYAnchor constraintEqualToAnchor:headerWrap.centerYAnchor]
	]];
	self.tableView.tableHeaderView = headerWrap;

	_emptyLabel = [[UILabel alloc] init];
	_emptyLabel.textAlignment = NSTextAlignmentCenter;
	_emptyLabel.numberOfLines = 0;
	_emptyLabel.textColor = [UIColor secondaryLabelColor];
	_emptyLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
	self.tableView.backgroundView = _emptyLabel;

	NSString* pkgTitle = LocalizedSheetString(nullptr, "Import Package (.package)", "Nhập gói (.package)", "导入机型包 (.package)", "パッケージを読み込む", "패키지 가져오기", "Импорт пакета", "Importer un paquet", "Paket importieren", "Importar paquete");
	NSString* dirTitle = LocalizedSheetString(nullptr, "Import Model Folder", "Nhập thư mục máy tính", "导入机型文件夹", "モデルフォルダを読み込む", "모델 폴더 가져오기", "Импорт папки модели", "Importer un dossier", "Modellordner importieren", "Importar carpeta de modelo");
	UIAction* pkgAction = [UIAction actionWithTitle:pkgTitle image:[UIImage systemImageNamed:@"doc.badge.plus"] identifier:nil handler:^(UIAction* a) {
		if (casioemu::ios::g_browserCallbacks.importModel) {
			casioemu::ios::g_browserCallbacks.importModel();
		}
	}];
	UIAction* dirAction = [UIAction actionWithTitle:dirTitle image:[UIImage systemImageNamed:@"folder.badge.plus"] identifier:nil handler:^(UIAction* a) {
		if (casioemu::ios::g_browserCallbacks.importFolder) {
			casioemu::ios::g_browserCallbacks.importFolder();
		}
	}];
	UIMenu* importMenu = [UIMenu menuWithTitle:@"" children:@[pkgAction, dirAction]];
	UIBarButtonItem* addBtn = [[UIBarButtonItem alloc]
	    initWithBarButtonSystemItem:UIBarButtonSystemItemAdd
	                           menu:importMenu];
	UIBarButtonItem* settingsBtn = [[UIBarButtonItem alloc]
	    initWithImage:[UIImage systemImageNamed:@"gearshape"]
	            style:UIBarButtonItemStylePlain
	           target:self
	           action:@selector(onTapSettings)];
	UIBarButtonItem* onlineBtn = [[UIBarButtonItem alloc]
	    initWithImage:[UIImage systemImageNamed:@"icloud.and.arrow.down"]
	            style:UIBarButtonItemStylePlain
	           target:self
	           action:@selector(onTapOnline)];
	self.navigationItem.leftBarButtonItem = onlineBtn;
	self.navigationItem.rightBarButtonItems = @[addBtn, settingsBtn];

	auto& settings = ThemeManager::Instance().Settings();
	if (settings.followSystemTheme) {
		self.navigationController.overrideUserInterfaceStyle = UIUserInterfaceStyleUnspecified;
	} else {
		self.navigationController.overrideUserInterfaceStyle = settings.isDarkMode ? UIUserInterfaceStyleDark : UIUserInterfaceStyleLight;
	}

	[self updateLocalizedChrome];
	[self reloadModelList];
}

- (void)viewDidAppear:(BOOL)animated {
	[super viewDidAppear:animated];
	if (!_checkedCopyright) {
		_checkedCopyright = YES;
		if (!std::filesystem::exists("hide_copyright_warn.flag")) {
			NSString* title = LocalizedSheetString(nullptr, "Notice", "Lưu ý", "注意", "お知らせ", "알림", "Уведомление", "Avis", "Hinweis", "Aviso");
			NSString* msg = LocalizedSheetString(nullptr,
			    "nX-U8EmuiOS is an open-source calculator emulator. Please use only legally dumped ROMs and resources that you own.",
			    "nX-U8EmuiOS là trình giả lập máy tính mã nguồn mở. Vui lòng chỉ sử dụng ROM và tài nguyên hợp pháp mà bạn sở hữu.",
			    "nX-U8EmuiOS 是一款开源计算器模拟器。请仅使用您合法拥有的 ROM 与资源。",
			    "nX-U8EmuiOS はオープンソースの電卓エミュレータです。ご自身が合法的に所有する ROM のみをご利用ください。",
			    "nX-U8EmuiOS는 오픈소스 계산기 에뮬레이터입니다. 합법적으로 소유한 ROM만 사용해 주세요.",
			    "nX-U8EmuiOS — эмулятор с открытым исходным кодом. Используйте только законно полученные ROM.",
			    "nX-U8EmuiOS est un émulateur open source. Utilisez uniquement des ROM que vous possédez légalement.",
			    "nX-U8EmuiOS ist ein Open-Source-Emulator. Bitte verwenden Sie nur rechtmäßig erworbene ROMs.",
			    "nX-U8EmuiOS es un emulador de código abierto. Use solo ROMs que posea legalmente.");
			UIAlertController* alert = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
			NSString* okTitle = LocalizedSheetString(nullptr, "OK", "Đồng ý", "确定", "OK", "확인", "ОК", "OK", "OK", "Aceptar");
			NSString* dontShow = LocalizedSheetString(nullptr, "Don't Show Again", "Không hiện lại", "不再显示", "今後表示しない", "다시 표시 안 함", "Больше не показывать", "Ne plus afficher", "Nicht mehr anzeigen", "No volver a mostrar");
			[alert addAction:[UIAlertAction actionWithTitle:okTitle style:UIAlertActionStyleDefault handler:nil]];
			[alert addAction:[UIAlertAction actionWithTitle:dontShow style:UIAlertActionStyleCancel handler:^(UIAlertAction* _Nonnull action) {
				std::ofstream ofs("hide_copyright_warn.flag");
				if (ofs) ofs << "1";
			}]];
			[self presentViewController:alert animated:YES completion:nil];
		}
	}
}

- (void)updateLocalizedChrome {
	self.title = LocalizedSheetString(nullptr, "Models", "Máy tính", "机型列表", "モデル一覧", "모델 목록", "Модели", "Modèles", "Modelle", "Modelos");
	_searchController.searchBar.placeholder = LocalizedSheetString(nullptr, "Search models...", "Tìm máy tính...", "搜索机型...", "モデルを検索...", "모델 검색...", "Поиск моделей...", "Rechercher...", "Modelle suchen...", "Buscar modelos...");
	[_filterSegment setTitle:LocalizedSheetString(nullptr, "All", "Tất cả", "全部", "すべて", "전체", "Все", "Tous", "Alle", "Todos") forSegmentAtIndex:0];
	[_filterSegment setTitle:LocalizedSheetString(nullptr, "Real HW", "Máy thật", "真机", "実機", "실기", "Реальное", "Matériel", "Echt", "Real") forSegmentAtIndex:1];
	[_filterSegment setTitle:LocalizedSheetString(nullptr, "Emu", "Giả lập", "模拟", "仮想", "가상", "Эмул.", "Émul.", "Emu", "Emu") forSegmentAtIndex:2];
	_emptyLabel.text = LocalizedSheetString(nullptr,
	    "No models found.\nTap + to import a ROM package (.zip).",
	    "Chưa có máy tính nào.\nNhấn + để nhập gói ROM (.zip).",
	    "未找到机型。\n点击右上角 + 导入 ROM 包 (.zip)。",
	    "モデルが見つかりません。\n右上の + から ROM パッケージ (.zip) を読み込んでください。",
	    "모델을 찾을 수 없습니다.\n오른쪽 위 + 버튼을 눌러 ROM 패키지(.zip)를 가져오세요.",
	    "Модели не найдены.\nНажмите +, чтобы импортировать ROM (.zip).",
	    "Aucun modèle trouvé.\nAppuyez sur + pour importer un ROM (.zip).",
	    "Keine Modelle gefunden.\nTippe auf +, um ein ROM-Paket (.zip) zu importieren.",
	    "No se encontraron modelos.\nPulsa + para importar un paquete ROM (.zip).");
}

- (void)onPullRefresh:(UIRefreshControl*)sender {
	if (casioemu::ios::g_browserCallbacks.reloadModels) {
		casioemu::ios::g_browserCallbacks.reloadModels();
	}
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
		[sender endRefreshing];
	});
}

- (void)onFilterChanged:(UISegmentedControl*)sender {
	[self applyFilter];
}

- (void)onTapOnline {
	CasioOnlineModelsViewController* ovc = [[CasioOnlineModelsViewController alloc] init];
	UINavigationController* nav = [[UINavigationController alloc] initWithRootViewController:ovc];
	if (@available(iOS 15.0, *)) {
		if (nav.sheetPresentationController) {
			nav.sheetPresentationController.detents = @[[UISheetPresentationControllerDetent largeDetent]];
			nav.sheetPresentationController.prefersGrabberVisible = YES;
		}
	}
	casioemu::ios::g_onlineNavController = nav;
	[self presentViewController:nav animated:YES completion:nil];
}

- (void)onTapImport {
	if (casioemu::ios::g_browserCallbacks.importModel) {
		casioemu::ios::g_browserCallbacks.importModel();
	}
}

- (void)onTapSettings {
	CasioBrowserSettingsViewController* vc = [[CasioBrowserSettingsViewController alloc] init];
	__weak CasioModelBrowserViewController* weakSelf = self;
	vc.onSettingsChanged = ^{
		CasioModelBrowserViewController* strongSelf = weakSelf;
		if (strongSelf) {
			[strongSelf updateLocalizedChrome];
			[strongSelf.tableView reloadData];
		}
	};
	UINavigationController* nav = [[UINavigationController alloc] initWithRootViewController:vc];
	if (@available(iOS 15.0, *)) {
		UISheetPresentationController* sheet = nav.sheetPresentationController;
		if (sheet) {
			sheet.detents = @[
				[UISheetPresentationControllerDetent mediumDetent],
				[UISheetPresentationControllerDetent largeDetent]
			];
			sheet.prefersGrabberVisible = YES;
			sheet.preferredCornerRadius = 20.0;
		}
	}
	[self presentViewController:nav animated:YES completion:nil];
}

- (void)reloadModelList {
	if (casioemu::ios::g_browserCallbacks.getModels) {
		_allModels = casioemu::ios::g_browserCallbacks.getModels();
	} else {
		_allModels.clear();
	}
	[self applyFilter];
}

- (void)applyFilter {
	_recentModels.clear();
	_filteredModels.clear();
	NSString* q = _searchController.searchBar.text ?: @"";
	NSString* qLower = [q lowercaseString];
	BOOL hasQuery = qLower.length > 0;
	NSInteger seg = _filterSegment.selectedSegmentIndex;

	for (const auto& m : _allModels) {
		if (seg == 1 && !m.realhw) continue;
		if (seg == 2 && m.realhw) continue;
		if (hasQuery) {
			NSString* hay = [[NSString stringWithFormat:@"%s %s %s %s", m.name.c_str(), m.id.c_str(), m.version.c_str(), m.path.c_str()] lowercaseString];
			if (![hay containsString:qLower]) continue;
		}
		if (m.isRecent && !hasQuery && seg == 0) {
			_recentModels.push_back(m);
		}
		_filteredModels.push_back(m);
	}
	_emptyLabel.hidden = !(_recentModels.empty() && _filteredModels.empty());
	[self.tableView reloadData];
}

- (void)updateSearchResultsForSearchController:(UISearchController*)searchController {
	[self applyFilter];
}

- (BOOL)hasRecentSection {
	return !_recentModels.empty();
}

- (NSInteger)numberOfSectionsInTableView:(UITableView*)tableView {
	return [self hasRecentSection] ? 2 : 1;
}

- (NSString*)tableView:(UITableView*)tableView titleForHeaderInSection:(NSInteger)section {
	if ([self hasRecentSection] && section == 0) {
		return LocalizedSheetString(nullptr, "Recently Used", "Gần đây", "最近使用", "最近使用", "최근 사용", "Недавние", "Récents", "Zuletzt verwendet", "Recientes");
	}
	return LocalizedSheetString(nullptr, "All Models", "Tất cả máy tính", "所有机型", "すべてのモデル", "모든 모델", "Все модели", "Tous les modèles", "Alle Modelle", "Todos los modelos");
}

- (NSInteger)tableView:(UITableView*)tableView numberOfRowsInSection:(NSInteger)section {
	if ([self hasRecentSection] && section == 0) {
		return static_cast<NSInteger>(_recentModels.size());
	}
	return static_cast<NSInteger>(_filteredModels.size());
}

- (const casioemu::ios::NativeModelEntry&)entryForIndexPath:(NSIndexPath*)indexPath {
	if ([self hasRecentSection] && indexPath.section == 0) {
		return _recentModels[indexPath.row];
	}
	return _filteredModels[indexPath.row];
}

- (UITableViewCell*)tableView:(UITableView*)tableView cellForRowAtIndexPath:(NSIndexPath*)indexPath {
	static NSString* cellId = @"CasioModelCell";
	UITableViewCell* cell = [tableView dequeueReusableCellWithIdentifier:cellId];
	if (!cell) {
		cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:cellId];
	}
	const auto& m = [self entryForIndexPath:indexPath];
	cell.textLabel.text = [NSString stringWithUTF8String:m.name.c_str()] ?: @"Model";
	cell.textLabel.font = [UIFont systemFontOfSize:17.0 weight:UIFontWeightSemibold];

	NSString* hwTag = m.realhw
	    ? LocalizedSheetString(nullptr, "Real HW", "Máy thật", "真机", "実機", "실기", "Реальное", "Matériel", "Echt", "Real")
	    : LocalizedSheetString(nullptr, "Emu", "Giả lập", "模拟", "仮想", "가상", "Эмул.", "Émul.", "Emu", "Emu");
	NSMutableArray<NSString*>* parts = [NSMutableArray array];
	if (!m.id.empty()) [parts addObject:[NSString stringWithUTF8String:m.id.c_str()]];
	if (!m.version.empty()) [parts addObject:[NSString stringWithUTF8String:m.version.c_str()]];
	[parts addObject:hwTag];
	cell.detailTextLabel.text = [parts componentsJoinedByString:@" • "];
	cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];

	cell.imageView.image = [UIImage systemImageNamed:(m.realhw ? @"cpu" : @"function")];
	cell.imageView.tintColor = m.realhw ? [UIColor systemOrangeColor] : [UIColor systemBlueColor];
	cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
	return cell;
}

- (void)tableView:(UITableView*)tableView didSelectRowAtIndexPath:(NSIndexPath*)indexPath {
	[tableView deselectRowAtIndexPath:indexPath animated:YES];
	std::string path = [self entryForIndexPath:indexPath].path;
	if (casioemu::ios::g_browserCallbacks.launchModel) {
		casioemu::ios::g_browserCallbacks.launchModel(path);
	}
}

- (UIContextMenuConfiguration*)tableView:(UITableView*)tableView contextMenuConfigurationForRowAtIndexPath:(NSIndexPath*)indexPath point:(CGPoint)point {
	const auto m = [self entryForIndexPath:indexPath];
	__weak CasioModelBrowserViewController* weakSelf = self;
	return [UIContextMenuConfiguration configurationWithIdentifier:indexPath
	    previewProvider:^UIViewController*() {
		    return [[CasioModelPreviewViewController alloc] initWithModel:m];
	    }
	    actionProvider:^UIMenu*(NSArray<UIMenuElement*>* suggestedActions) {
		    NSString* launchTitle = LocalizedSheetString(nullptr, "Launch", "Mở máy", "启动", "起動", "실행", "Запустить", "Lancer", "Starten", "Iniciar");
		    NSString* editTitle = LocalizedSheetString(nullptr, "Edit / Rename", "Sửa / Đổi tên", "编辑 / 重命名", "編集 / 名前変更", "편집 / 이름 변경", "Изменить / Переименовать", "Modifier / Renommer", "Bearbeiten / Umbenennen", "Editar / Renombrar");
		    NSString* exportTitle = LocalizedSheetString(nullptr, "Export", "Xuất gói", "导出", "書き出す", "내보내기", "Экспорт", "Exporter", "Exportieren", "Exportar");
		    NSString* delTitle = LocalizedSheetString(nullptr, "Delete", "Xóa", "删除", "削除", "삭제", "Удалить", "Supprimer", "Löschen", "Eliminar");

		    UIAction* launchAct = [UIAction actionWithTitle:launchTitle image:[UIImage systemImageNamed:@"play.fill"] identifier:nil handler:^(UIAction* a) {
			    if (casioemu::ios::g_browserCallbacks.launchModel) {
				    casioemu::ios::g_browserCallbacks.launchModel(m.path);
			    }
		    }];

		    UIAction* editAct = [UIAction actionWithTitle:editTitle image:[UIImage systemImageNamed:@"pencil"] identifier:nil handler:^(UIAction* a) {
			    CasioModelBrowserViewController* strongSelf = weakSelf;
			    if (!strongSelf) return;
			    CasioModelEditViewController* evc = [[CasioModelEditViewController alloc] initWithModel:m onSaved:^{
				    CasioModelBrowserViewController* s2 = weakSelf;
				    if (s2) [s2 reloadModelList];
			    }];
			    UINavigationController* nav = [[UINavigationController alloc] initWithRootViewController:evc];
			    if (@available(iOS 15.0, *)) {
				    if (nav.sheetPresentationController) {
					    nav.sheetPresentationController.detents = @[[UISheetPresentationControllerDetent mediumDetent], [UISheetPresentationControllerDetent largeDetent]];
					    nav.sheetPresentationController.prefersGrabberVisible = YES;
				    }
			    }
			    [strongSelf presentViewController:nav animated:YES completion:nil];
		    }];

		    UIAction* exportAct = [UIAction actionWithTitle:exportTitle image:[UIImage systemImageNamed:@"square.and.arrow.up"] identifier:nil handler:^(UIAction* a) {
			    CasioModelBrowserViewController* strongSelf = weakSelf;
			    if (!strongSelf) return;
			    CasioModelExportViewController* xvc = [[CasioModelExportViewController alloc] initWithModel:m];
			    UINavigationController* nav = [[UINavigationController alloc] initWithRootViewController:xvc];
			    if (@available(iOS 15.0, *)) {
				    if (nav.sheetPresentationController) {
					    nav.sheetPresentationController.detents = @[[UISheetPresentationControllerDetent mediumDetent]];
					    nav.sheetPresentationController.prefersGrabberVisible = YES;
				    }
			    }
			    [strongSelf presentViewController:nav animated:YES completion:nil];
		    }];

		    UIAction* delAct = [UIAction actionWithTitle:delTitle image:[UIImage systemImageNamed:@"trash"] identifier:nil handler:^(UIAction* a) {
			    CasioModelBrowserViewController* strongSelf = weakSelf;
			    if (!strongSelf) return;
			    NSString* confirmTitle = LocalizedSheetString(nullptr, "Delete Model?", "Xóa máy tính?", "删除机型？", "モデルを削除しますか？", "모델을 삭제할까요?", "Удалить модель?", "Supprimer le modèle ?", "Modell löschen?", "¿Eliminar modelo?");
			    NSString* modelName = [NSString stringWithUTF8String:m.name.c_str()] ?: @"Model";
			    UIAlertController* alert = [UIAlertController alertControllerWithTitle:confirmTitle message:modelName preferredStyle:UIAlertControllerStyleAlert];
			    NSString* cancelTitle = LocalizedSheetString(nullptr, "Cancel", "Hủy", "取消", "キャンセル", "취소", "Отмена", "Annuler", "Abbrechen", "Cancelar");
			    [alert addAction:[UIAlertAction actionWithTitle:cancelTitle style:UIAlertActionStyleCancel handler:nil]];
			    [alert addAction:[UIAlertAction actionWithTitle:delTitle style:UIAlertActionStyleDestructive handler:^(UIAlertAction* _Nonnull act) {
				    if (casioemu::ios::g_browserCallbacks.deleteModel) {
					    casioemu::ios::g_browserCallbacks.deleteModel(m.path);
				    }
				    CasioModelBrowserViewController* s2 = weakSelf;
				    if (s2) [s2 reloadModelList];
			    }]];
			    [strongSelf presentViewController:alert animated:YES completion:nil];
		    }];
		    delAct.attributes = UIMenuElementAttributesDestructive;

		    return [UIMenu menuWithTitle:@"" children:@[launchAct, editAct, exportAct, delAct]];
	    }];
}

- (void)tableView:(UITableView*)tableView willPerformPreviewActionForMenuWithConfiguration:(UIContextMenuConfiguration*)configuration animator:(id<UIContextMenuInteractionCommitAnimating>)animator {
	NSIndexPath* indexPath = (NSIndexPath*)configuration.identifier;
	if (![indexPath isKindOfClass:[NSIndexPath class]]) return;
	const auto m = [self entryForIndexPath:indexPath];
	[animator addCompletion:^{
		if (casioemu::ios::g_browserCallbacks.launchModel) {
			casioemu::ios::g_browserCallbacks.launchModel(m.path);
		}
	}];
}

- (UISwipeActionsConfiguration*)tableView:(UITableView*)tableView trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath*)indexPath {
	const auto m = [self entryForIndexPath:indexPath];
	NSString* delTitle = LocalizedSheetString(nullptr, "Delete", "Xóa", "删除", "削除", "삭제", "Удалить", "Supprimer", "Löschen", "Eliminar");
	__weak CasioModelBrowserViewController* weakSelf = self;
	UIContextualAction* delAction = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive title:delTitle handler:^(UIContextualAction* action, UIView* sourceView, void (^completionHandler)(BOOL)) {
		NSString* confirmTitle = LocalizedSheetString(nullptr, "Delete Model?", "Xóa máy tính?", "删除机型？", "モデルを削除しますか？", "모델을 삭제할까요?", "Удалить модель?", "Supprimer le modèle ?", "Modell löschen?", "¿Eliminar modelo?");
		NSString* modelName = [NSString stringWithUTF8String:m.name.c_str()] ?: @"Model";
		UIAlertController* alert = [UIAlertController alertControllerWithTitle:confirmTitle message:modelName preferredStyle:UIAlertControllerStyleAlert];
		NSString* cancelTitle = LocalizedSheetString(nullptr, "Cancel", "Hủy", "取消", "キャンセル", "취소", "Отмена", "Annuler", "Abbrechen", "Cancelar");
		[alert addAction:[UIAlertAction actionWithTitle:cancelTitle style:UIAlertActionStyleCancel handler:^(UIAlertAction* _Nonnull a) {
			completionHandler(NO);
		}]];
		[alert addAction:[UIAlertAction actionWithTitle:delTitle style:UIAlertActionStyleDestructive handler:^(UIAlertAction* _Nonnull a) {
			if (casioemu::ios::g_browserCallbacks.deleteModel) {
				casioemu::ios::g_browserCallbacks.deleteModel(m.path);
			}
			CasioModelBrowserViewController* strongSelf = weakSelf;
			if (strongSelf) {
				[strongSelf reloadModelList];
			}
			completionHandler(YES);
		}]];
		CasioModelBrowserViewController* strongSelf = weakSelf;
		if (strongSelf) {
			[strongSelf presentViewController:alert animated:YES completion:nil];
		} else {
			completionHandler(NO);
		}
	}];
	return [UISwipeActionsConfiguration configurationWithActions:@[delAction]];
}

@end

@interface CasioIpadSplitDividerView : UIView <UIPointerInteractionDelegate>
@property (nonatomic, strong) UIView* handlePill;
@end

@implementation CasioIpadSplitDividerView
- (instancetype)initWithFrame:(CGRect)frame {
	self = [super initWithFrame:frame];
	if (self) {
		self.backgroundColor = [UIColor clearColor];
		_handlePill = [[UIView alloc] init];
		_handlePill.backgroundColor = [[UIColor labelColor] colorWithAlphaComponent:0.32];
		_handlePill.layer.cornerRadius = 2.5;
		_handlePill.translatesAutoresizingMaskIntoConstraints = NO;
		[self addSubview:_handlePill];
		[NSLayoutConstraint activateConstraints:@[
			[_handlePill.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
			[_handlePill.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
			[_handlePill.widthAnchor constraintEqualToConstant:5.0],
			[_handlePill.heightAnchor constraintEqualToConstant:44.0]
		]];
		UIPanGestureRecognizer* pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onPan:)];
		[self addGestureRecognizer:pan];
		if (@available(iOS 13.4, *)) {
			[self addInteraction:[[UIPointerInteraction alloc] initWithDelegate:self]];
		}
	}
	return self;
}

- (void)onPan:(UIPanGestureRecognizer*)pan {
	UIView* host = self.superview;
	if (!host) return;
	if (pan.state == UIGestureRecognizerStateBegan) {
		casioemu::ios::g_ipadDividerDragging.store(true, std::memory_order_relaxed);
		self.handlePill.backgroundColor = [UIColor systemBlueColor];
	} else if (pan.state == UIGestureRecognizerStateChanged) {
		CGPoint loc = [pan locationInView:host];
		UIEdgeInsets safe = host.safeAreaInsets;
		CGFloat safeW = MAX(240.0, host.bounds.size.width - safe.left - safe.right);
		float ratio = static_cast<float>((loc.x - safe.left) / safeW);
		ratio = std::clamp(ratio, 0.25f, 0.60f);
		casioemu::ios::SetIpadSplitRatio(ratio);
		CGFloat x = safe.left + safeW * ratio;
		self.center = CGPointMake(x, self.center.y);
	} else {
		casioemu::ios::g_ipadDividerDragging.store(false, std::memory_order_relaxed);
		self.handlePill.backgroundColor = [[UIColor labelColor] colorWithAlphaComponent:0.32];
	}
}

- (UIPointerStyle*)pointerInteraction:(UIPointerInteraction*)interaction styleForRegion:(UIPointerRegion*)region API_AVAILABLE(ios(13.4)) {
	UITargetedPreview* preview = [[UITargetedPreview alloc] initWithView:self.handlePill];
	return [UIPointerStyle styleWithEffect:[UIPointerEffect effectWithPreview:preview]
	                                  shape:[UIPointerShape shapeWithRoundedRect:self.handlePill.frame cornerRadius:2.5]];
}
@end

typedef NS_ENUM(NSInteger, CasioIpadSidebarFilter) {
	CasioIpadSidebarFilterAll = 0,
	CasioIpadSidebarFilterRecent,
	CasioIpadSidebarFilterRealHW,
	CasioIpadSidebarFilterEmu,
	CasioIpadSidebarFilterES,
	CasioIpadSidebarFilterESP,
	CasioIpadSidebarFilterCWX,
	CasioIpadSidebarFilterCWII,
	CasioIpadSidebarFilterFx5800p,
	CasioIpadSidebarFilterTI,
	CasioIpadSidebarFilterTIMV,
	CasioIpadSidebarFilterSolarII,
	CasioIpadSidebarFilterEPS6800,
	CasioIpadSidebarFilterEPS6009,
	CasioIpadSidebarFilterEPS9500,
	CasioIpadSidebarFilterEPS6800W192
};

@interface CasioIpadModelGridCell : UICollectionViewCell <UIPointerInteractionDelegate>
@property (nonatomic, strong) UIImageView* thumbView;
@property (nonatomic, strong) UILabel* nameLabel;
@property (nonatomic, strong) UILabel* metaLabel;
@property (nonatomic, strong) UILabel* badgeLabel;
@property (nonatomic, copy) NSString* representedImagePath;
@end

@implementation CasioIpadModelGridCell
- (instancetype)initWithFrame:(CGRect)frame {
	self = [super initWithFrame:frame];
	if (self) {
		self.contentView.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
		self.contentView.layer.cornerRadius = 14.0;
		self.contentView.layer.borderWidth = 0.5;
		self.contentView.layer.borderColor = [[UIColor separatorColor] colorWithAlphaComponent:0.35].CGColor;
		self.contentView.clipsToBounds = YES;

		_thumbView = [[UIImageView alloc] init];
		_thumbView.contentMode = UIViewContentModeScaleAspectFit;
		_thumbView.backgroundColor = [UIColor tertiarySystemGroupedBackgroundColor];
		_thumbView.translatesAutoresizingMaskIntoConstraints = NO;

		_badgeLabel = [[UILabel alloc] init];
		_badgeLabel.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightSemibold];
		_badgeLabel.textColor = [UIColor whiteColor];
		_badgeLabel.textAlignment = NSTextAlignmentCenter;
		_badgeLabel.layer.cornerRadius = 6.0;
		_badgeLabel.clipsToBounds = YES;
		_badgeLabel.translatesAutoresizingMaskIntoConstraints = NO;

		_nameLabel = [[UILabel alloc] init];
		_nameLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightSemibold];
		_nameLabel.numberOfLines = 1;
		_nameLabel.translatesAutoresizingMaskIntoConstraints = NO;

		_metaLabel = [[UILabel alloc] init];
		_metaLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightRegular];
		_metaLabel.textColor = [UIColor secondaryLabelColor];
		_metaLabel.numberOfLines = 1;
		_metaLabel.translatesAutoresizingMaskIntoConstraints = NO;

		[self.contentView addSubview:_thumbView];
		[self.contentView addSubview:_badgeLabel];
		[self.contentView addSubview:_nameLabel];
		[self.contentView addSubview:_metaLabel];

		[NSLayoutConstraint activateConstraints:@[
			[_thumbView.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],
			[_thumbView.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor],
			[_thumbView.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor],
			[_thumbView.heightAnchor constraintEqualToAnchor:self.contentView.heightAnchor multiplier:0.66],

			[_badgeLabel.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:8.0],
			[_badgeLabel.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-8.0],
			[_badgeLabel.heightAnchor constraintEqualToConstant:20.0],
			[_badgeLabel.widthAnchor constraintGreaterThanOrEqualToConstant:42.0],

			[_nameLabel.topAnchor constraintEqualToAnchor:_thumbView.bottomAnchor constant:8.0],
			[_nameLabel.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:10.0],
			[_nameLabel.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-10.0],

			[_metaLabel.topAnchor constraintEqualToAnchor:_nameLabel.bottomAnchor constant:2.0],
			[_metaLabel.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:10.0],
			[_metaLabel.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-10.0]
		]];

		if (@available(iOS 13.4, *)) {
			[self.contentView addInteraction:[[UIPointerInteraction alloc] initWithDelegate:self]];
		}
	}
	return self;
}

- (UIPointerStyle*)pointerInteraction:(UIPointerInteraction*)interaction styleForRegion:(UIPointerRegion*)region API_AVAILABLE(ios(13.4)) {
	UITargetedPreview* preview = [[UITargetedPreview alloc] initWithView:self.contentView];
	return [UIPointerStyle styleWithEffect:[UIPointerLiftEffect effectWithPreview:preview] shape:nil];
}
@end

@interface CasioIpadModelGridViewController : UICollectionViewController <UISearchResultsUpdating, UICollectionViewDelegateFlowLayout, UIDropInteractionDelegate>
@property (nonatomic, assign) CasioIpadSidebarFilter activeFilter;
@property (nonatomic, copy) void (^onModelsUpdated)(void);
- (NSInteger)countForFilter:(CasioIpadSidebarFilter)filter;
- (void)reloadModelList;
- (void)focusSearch;
- (void)updateLocalizedChrome;
- (void)onTapOnline;
- (void)onTapSettings:(id)sender;
@end

@implementation CasioIpadModelGridViewController {
	std::vector<casioemu::ios::NativeModelEntry> _allModels;
	std::vector<casioemu::ios::NativeModelEntry> _filteredModels;
	UISearchController* _searchController;
	UILabel* _emptyLabel;
	NSCache<NSString*, UIImage*>* _thumbCache;
	dispatch_queue_t _thumbQueue;
	BOOL _checkedCopyright;
}

- (instancetype)init {
	UICollectionViewFlowLayout* layout = [[UICollectionViewFlowLayout alloc] init];
	layout.sectionInset = UIEdgeInsetsMake(16.0, 16.0, 24.0, 16.0);
	layout.minimumInteritemSpacing = 14.0;
	layout.minimumLineSpacing = 14.0;
	self = [super initWithCollectionViewLayout:layout];
	if (self) {
		_activeFilter = CasioIpadSidebarFilterAll;
		_thumbCache = [[NSCache alloc] init];
		_thumbCache.countLimit = 80;
		_thumbQueue = dispatch_queue_create("com.casioemu.ipad.thumbs", DISPATCH_QUEUE_CONCURRENT);
	}
	return self;
}

- (void)viewDidLoad {
	[super viewDidLoad];
	self.collectionView.backgroundColor = [UIColor systemGroupedBackgroundColor];
	self.collectionView.alwaysBounceVertical = YES;
	[self.collectionView registerClass:[CasioIpadModelGridCell class] forCellWithReuseIdentifier:@"CasioIpadModelGridCell"];

	_searchController = [[UISearchController alloc] initWithSearchResultsController:nil];
	_searchController.searchResultsUpdater = self;
	_searchController.obscuresBackgroundDuringPresentation = NO;
	self.navigationItem.searchController = _searchController;
	self.navigationItem.hidesSearchBarWhenScrolling = NO;
	self.definesPresentationContext = YES;

	UIRefreshControl* refresh = [[UIRefreshControl alloc] init];
	[refresh addTarget:self action:@selector(onPullRefresh:) forControlEvents:UIControlEventValueChanged];
	self.collectionView.refreshControl = refresh;

	_emptyLabel = [[UILabel alloc] init];
	_emptyLabel.textAlignment = NSTextAlignmentCenter;
	_emptyLabel.numberOfLines = 0;
	_emptyLabel.textColor = [UIColor secondaryLabelColor];
	_emptyLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
	self.collectionView.backgroundView = _emptyLabel;

	NSString* pkgTitle = LocalizedSheetString(nullptr, "Import Package (.package)", "Nhập gói (.package)", "导入机型包 (.package)", "パッケージを読み込む", "패키지 가져오기", "Импорт пакета", "Importer un paquet", "Paket importieren", "Importar paquete");
	NSString* dirTitle = LocalizedSheetString(nullptr, "Import Model Folder", "Nhập thư mục máy tính", "导入机型文件夹", "モデルフォルダを読み込む", "모델 폴더 가져오기", "Импорт папки модели", "Importer un dossier", "Modellordner importieren", "Importar carpeta de modelo");
	UIAction* pkgAction = [UIAction actionWithTitle:pkgTitle image:[UIImage systemImageNamed:@"doc.badge.plus"] identifier:nil handler:^(UIAction* a) {
		if (casioemu::ios::g_browserCallbacks.importModel) casioemu::ios::g_browserCallbacks.importModel();
	}];
	UIAction* dirAction = [UIAction actionWithTitle:dirTitle image:[UIImage systemImageNamed:@"folder.badge.plus"] identifier:nil handler:^(UIAction* a) {
		if (casioemu::ios::g_browserCallbacks.importFolder) casioemu::ios::g_browserCallbacks.importFolder();
	}];
	UIMenu* importMenu = [UIMenu menuWithTitle:@"" children:@[pkgAction, dirAction]];
	UIBarButtonItem* addBtn = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd menu:importMenu];
	UIBarButtonItem* onlineBtn = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"icloud.and.arrow.down"] style:UIBarButtonItemStylePlain target:self action:@selector(onTapOnline)];
	UIBarButtonItem* settingsBtn = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"gearshape"] style:UIBarButtonItemStylePlain target:self action:@selector(onTapSettings:)];
	self.navigationItem.rightBarButtonItems = @[addBtn, onlineBtn, settingsBtn];

	[self.collectionView addInteraction:[[UIDropInteraction alloc] initWithDelegate:self]];
	[self updateLocalizedChrome];
	[self reloadModelList];
}

- (void)viewDidAppear:(BOOL)animated {
	[super viewDidAppear:animated];
	if (!_checkedCopyright) {
		_checkedCopyright = YES;
		if (!std::filesystem::exists("hide_copyright_warn.flag")) {
			NSString* title = LocalizedSheetString(nullptr, "Notice", "Lưu ý", "注意", "お知らせ", "알림", "Уведомление", "Avis", "Hinweis", "Aviso");
			NSString* msg = LocalizedSheetString(nullptr,
			    "nX-U8EmuiOS is an open-source calculator emulator. Please use only legally dumped ROMs and resources that you own.",
			    "nX-U8EmuiOS là trình giả lập máy tính mã nguồn mở. Vui lòng chỉ sử dụng ROM và tài nguyên hợp pháp mà bạn sở hữu.",
			    "nX-U8EmuiOS 是一款开源计算器模拟器。请仅使用您合法拥有的 ROM 与资源。",
			    "nX-U8EmuiOS はオープンソースの電卓エミュレータです。ご自身が合法的に所有する ROM のみをご利用ください。",
			    "nX-U8EmuiOS는 오픈소스 계산기 에뮬레이터입니다. 합법적으로 소유한 ROM만 사용해 주세요.",
			    "nX-U8EmuiOS — эмулятор с открытым исходным кодом. Используйте только законно полученные ROM.",
			    "nX-U8EmuiOS est un émulateur open source. Utilisez uniquement des ROM que vous possédez légalement.",
			    "nX-U8EmuiOS ist ein Open-Source-Emulator. Bitte verwenden Sie nur rechtmäßig erworbene ROMs.",
			    "nX-U8EmuiOS es un emulador de código abierto. Use solo ROMs que posea legalmente.");
			UIAlertController* alert = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
			NSString* okTitle = LocalizedSheetString(nullptr, "OK", "Đồng ý", "确定", "OK", "확인", "ОК", "OK", "OK", "Aceptar");
			NSString* dontShow = LocalizedSheetString(nullptr, "Don't Show Again", "Không hiện lại", "不再显示", "今後表示しない", "다시 표시 안 함", "Больше не показывать", "Ne plus afficher", "Nicht mehr anzeigen", "No volver a mostrar");
			[alert addAction:[UIAlertAction actionWithTitle:okTitle style:UIAlertActionStyleDefault handler:nil]];
			[alert addAction:[UIAlertAction actionWithTitle:dontShow style:UIAlertActionStyleCancel handler:^(UIAlertAction* _Nonnull action) {
				std::ofstream ofs("hide_copyright_warn.flag");
				if (ofs) ofs << "1";
			}]];
			[self presentViewController:alert animated:YES completion:nil];
		}
	}
}

- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
	[super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
	[coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
		[self.collectionView.collectionViewLayout invalidateLayout];
	} completion:nil];
}

- (void)updateLocalizedChrome {
	self.title = LocalizedSheetString(nullptr, "Models", "Máy tính", "机型列表", "モデル一覧", "모델 목록", "Модели", "Modèles", "Modelle", "Modelos");
	_searchController.searchBar.placeholder = LocalizedSheetString(nullptr, "Search models...", "Tìm máy tính...", "搜索机型...", "モデルを検索...", "모델 검색...", "Поиск моделей...", "Rechercher...", "Modelle suchen...", "Buscar modelos...");
	_emptyLabel.text = LocalizedSheetString(nullptr,
	    "No models found.\nTap + or drop a .package / folder here.",
	    "Chưa có máy tính nào.\nNhấn + hoặc kéo thả file .package / thư mục vào đây.",
	    "未找到机型。\n点击 + 或拖放 .package / 文件夹到此处。",
	    "モデルが見つかりません。\n+ をタップするか、.package / フォルダをドロップしてください。",
	    "모델을 찾을 수 없습니다.\n+ 를 누르거나 .package / 폴더를 여기에 놓으세요.",
	    "Модели не найдены.\nНажмите + или перетащите .package / папку сюда.",
	    "Aucun modèle trouvé.\nAppuyez sur + ou déposez un .package / dossier ici.",
	    "Keine Modelle gefunden.\nTippe auf + oder ziehe ein .package / einen Ordner hierher.",
	    "No se encontraron modelos.\nPulsa + o suelta un .package / carpeta aquí.");
}

- (void)focusSearch {
	_searchController.active = YES;
	[_searchController.searchBar becomeFirstResponder];
}

- (void)onPullRefresh:(UIRefreshControl*)sender {
	if (casioemu::ios::g_browserCallbacks.reloadModels) casioemu::ios::g_browserCallbacks.reloadModels();
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
		[sender endRefreshing];
	});
}

- (void)onTapOnline {
	CasioOnlineModelsViewController* ovc = [[CasioOnlineModelsViewController alloc] init];
	UINavigationController* nav = [[UINavigationController alloc] initWithRootViewController:ovc];
	nav.modalPresentationStyle = UIModalPresentationFormSheet;
	casioemu::ios::g_onlineNavController = nav;
	[self presentViewController:nav animated:YES completion:nil];
}

- (void)onTapSettings:(id)sender {
	CasioBrowserSettingsViewController* vc = [[CasioBrowserSettingsViewController alloc] init];
	__weak CasioIpadModelGridViewController* weakSelf = self;
	vc.onSettingsChanged = ^{
		CasioIpadModelGridViewController* strongSelf = weakSelf;
		if (strongSelf) {
			[strongSelf updateLocalizedChrome];
			[strongSelf.collectionView reloadData];
		}
	};
	UINavigationController* nav = [[UINavigationController alloc] initWithRootViewController:vc];
	nav.modalPresentationStyle = UIModalPresentationPopover;
	if ([sender isKindOfClass:[UIBarButtonItem class]]) {
		nav.popoverPresentationController.barButtonItem = (UIBarButtonItem*)sender;
	}
	[self presentViewController:nav animated:YES completion:nil];
}

- (void)setActiveFilter:(CasioIpadSidebarFilter)activeFilter {
	_activeFilter = activeFilter;
	[self applyFilter];
}

- (BOOL)model:(const casioemu::ios::NativeModelEntry&)m matchesFilter:(CasioIpadSidebarFilter)f {
	switch (f) {
		case CasioIpadSidebarFilterAll: return YES;
		case CasioIpadSidebarFilterRecent: return m.isRecent;
		case CasioIpadSidebarFilterRealHW: return m.realhw;
		case CasioIpadSidebarFilterEmu: return !m.realhw;
		case CasioIpadSidebarFilterES: return m.type == "ES";
		case CasioIpadSidebarFilterESP: return m.type == "ESP" || m.type == "ESP2nd";
		case CasioIpadSidebarFilterCWX: return m.type == "CWX";
		case CasioIpadSidebarFilterCWII: return m.type == "CWII";
		case CasioIpadSidebarFilterFx5800p: return m.type == "Fx5800p";
		case CasioIpadSidebarFilterTI: return m.type == "TI";
		case CasioIpadSidebarFilterTIMV: return m.type == "TI MV";
		case CasioIpadSidebarFilterSolarII: return m.type == "SolarII";
		case CasioIpadSidebarFilterEPS6800: return m.type == "EPS6800";
		case CasioIpadSidebarFilterEPS6009: return m.type == "EPS6009";
		case CasioIpadSidebarFilterEPS9500: return m.type == "EPS9500";
		case CasioIpadSidebarFilterEPS6800W192: return m.type == "EPS6800_W192";
	}
	return YES;
}

- (NSInteger)countForFilter:(CasioIpadSidebarFilter)filter {
	NSInteger c = 0;
	for (const auto& m : _allModels) {
		if ([self model:m matchesFilter:filter]) ++c;
	}
	return c;
}

- (void)reloadModelList {
	if (casioemu::ios::g_browserCallbacks.getModels) {
		_allModels = casioemu::ios::g_browserCallbacks.getModels();
	} else {
		_allModels.clear();
	}
	[self applyFilter];
	if (self.onModelsUpdated) self.onModelsUpdated();
}

- (void)applyFilter {
	_filteredModels.clear();
	NSString* q = _searchController.searchBar.text ?: @"";
	NSString* qLower = [q lowercaseString];
	BOOL hasQuery = qLower.length > 0;

	for (const auto& m : _allModels) {
		if (![self model:m matchesFilter:_activeFilter]) continue;
		if (hasQuery) {
			NSString* hay = [[NSString stringWithFormat:@"%s %s %s %s", m.name.c_str(), m.id.c_str(), m.version.c_str(), m.type.c_str()] lowercaseString];
			if (![hay containsString:qLower]) continue;
		}
		_filteredModels.push_back(m);
	}
	_emptyLabel.hidden = !_filteredModels.empty();
	[self.collectionView reloadData];
}

- (void)updateSearchResultsForSearchController:(UISearchController*)searchController {
	[self applyFilter];
}

- (NSInteger)collectionView:(UICollectionView*)collectionView numberOfItemsInSection:(NSInteger)section {
	return static_cast<NSInteger>(_filteredModels.size());
}

- (CGSize)collectionView:(UICollectionView*)collectionView layout:(UICollectionViewLayout*)collectionViewLayout sizeForItemAtIndexPath:(NSIndexPath*)indexPath {
	CGFloat avail = collectionView.bounds.size.width - 32.0;
	NSInteger cols = 2;
	if (avail >= 860.0) cols = 4;
	else if (avail >= 560.0) cols = 3;
	CGFloat spacing = 14.0 * (cols - 1);
	CGFloat w = floor((avail - spacing) / cols);
	return CGSizeMake(MAX(130.0, w), MAX(165.0, w * 1.15));
}

- (UICollectionViewCell*)collectionView:(UICollectionView*)collectionView cellForItemAtIndexPath:(NSIndexPath*)indexPath {
	CasioIpadModelGridCell* cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"CasioIpadModelGridCell" forIndexPath:indexPath];
	const auto& m = _filteredModels[indexPath.item];
	cell.nameLabel.text = [NSString stringWithUTF8String:m.name.c_str()] ?: @"Model";
	NSMutableArray<NSString*>* parts = [NSMutableArray array];
	if (!m.type.empty()) [parts addObject:[NSString stringWithUTF8String:m.type.c_str()]];
	if (!m.version.empty()) [parts addObject:[NSString stringWithUTF8String:m.version.c_str()]];
	cell.metaLabel.text = parts.count > 0 ? [parts componentsJoinedByString:@" • "] : [NSString stringWithUTF8String:m.id.c_str()];

	cell.badgeLabel.text = m.realhw ? @" REAL " : @" EMU ";
	cell.badgeLabel.backgroundColor = m.realhw ? [UIColor systemOrangeColor] : [UIColor systemBlueColor];

	NSString* imgPath = m.interfaceImagePath.empty() ? nil : [NSString stringWithUTF8String:m.interfaceImagePath.c_str()];
	cell.representedImagePath = imgPath;
	UIImage* cached = imgPath ? [_thumbCache objectForKey:imgPath] : nil;
	if (cached) {
		cell.thumbView.image = cached;
		cell.thumbView.contentMode = UIViewContentModeScaleAspectFit;
	} else {
		UIImageSymbolConfiguration* cfg = [UIImageSymbolConfiguration configurationWithPointSize:38.0 weight:UIImageSymbolWeightMedium];
		cell.thumbView.image = [UIImage systemImageNamed:(m.realhw ? @"cpu" : @"function") withConfiguration:cfg];
		cell.thumbView.tintColor = m.realhw ? [UIColor systemOrangeColor] : [UIColor systemBlueColor];
		cell.thumbView.contentMode = UIViewContentModeCenter;
		if (imgPath && ![[imgPath lowercaseString] hasSuffix:@".svg"]) {
			__weak CasioIpadModelGridCell* weakCell = cell;
			NSCache<NSString*, UIImage*>* cache = _thumbCache;
			dispatch_async(_thumbQueue, ^{
				UIImage* loaded = [UIImage imageWithContentsOfFile:imgPath];
				if (!loaded) return;
				[cache setObject:loaded forKey:imgPath];
				dispatch_async(dispatch_get_main_queue(), ^{
					CasioIpadModelGridCell* strongCell = weakCell;
					if (strongCell && [strongCell.representedImagePath isEqualToString:imgPath]) {
						strongCell.thumbView.image = loaded;
						strongCell.thumbView.contentMode = UIViewContentModeScaleAspectFit;
					}
				});
			});
		}
	}
	return cell;
}

- (void)collectionView:(UICollectionView*)collectionView didSelectItemAtIndexPath:(NSIndexPath*)indexPath {
	std::string path = _filteredModels[indexPath.item].path;
	if (casioemu::ios::g_browserCallbacks.launchModel) {
		casioemu::ios::g_browserCallbacks.launchModel(path);
	}
}

- (UIContextMenuConfiguration*)collectionView:(UICollectionView*)collectionView contextMenuConfigurationForItemAtIndexPath:(NSIndexPath*)indexPath point:(CGPoint)point {
	const auto m = _filteredModels[indexPath.item];
	__weak CasioIpadModelGridViewController* weakSelf = self;
	return [UIContextMenuConfiguration configurationWithIdentifier:indexPath
	    previewProvider:^UIViewController*() {
		    return [[CasioModelPreviewViewController alloc] initWithModel:m];
	    }
	    actionProvider:^UIMenu*(NSArray<UIMenuElement*>* suggestedActions) {
		    NSString* launchTitle = LocalizedSheetString(nullptr, "Launch", "Mở máy", "启动", "起動", "실행", "Запустить", "Lancer", "Starten", "Iniciar");
		    NSString* editTitle = LocalizedSheetString(nullptr, "Edit / Rename", "Sửa / Đổi tên", "编辑 / 重命名", "編集 / 名前変更", "편집 / 이름 변경", "Изменить / Переименовать", "Modifier / Renommer", "Bearbeiten / Umbenennen", "Editar / Renombrar");
		    NSString* exportTitle = LocalizedSheetString(nullptr, "Export", "Xuất gói", "导出", "書き出す", "내보내기", "Экспорт", "Exporter", "Exportieren", "Exportar");
		    NSString* delTitle = LocalizedSheetString(nullptr, "Delete", "Xóa", "删除", "削除", "삭제", "Удалить", "Supprimer", "Löschen", "Eliminar");

		    UIAction* launchAct = [UIAction actionWithTitle:launchTitle image:[UIImage systemImageNamed:@"play.fill"] identifier:nil handler:^(UIAction* a) {
			    if (casioemu::ios::g_browserCallbacks.launchModel) casioemu::ios::g_browserCallbacks.launchModel(m.path);
		    }];
		    UIAction* editAct = [UIAction actionWithTitle:editTitle image:[UIImage systemImageNamed:@"pencil"] identifier:nil handler:^(UIAction* a) {
			    CasioIpadModelGridViewController* strongSelf = weakSelf;
			    if (!strongSelf) return;
			    CasioModelEditViewController* evc = [[CasioModelEditViewController alloc] initWithModel:m onSaved:^{
				    CasioIpadModelGridViewController* s2 = weakSelf;
				    if (s2) [s2 reloadModelList];
			    }];
			    UINavigationController* nav = [[UINavigationController alloc] initWithRootViewController:evc];
			    nav.modalPresentationStyle = UIModalPresentationFormSheet;
			    [strongSelf presentViewController:nav animated:YES completion:nil];
		    }];
		    UIAction* exportAct = [UIAction actionWithTitle:exportTitle image:[UIImage systemImageNamed:@"square.and.arrow.up"] identifier:nil handler:^(UIAction* a) {
			    CasioIpadModelGridViewController* strongSelf = weakSelf;
			    if (!strongSelf) return;
			    CasioModelExportViewController* xvc = [[CasioModelExportViewController alloc] initWithModel:m];
			    UINavigationController* nav = [[UINavigationController alloc] initWithRootViewController:xvc];
			    nav.modalPresentationStyle = UIModalPresentationFormSheet;
			    [strongSelf presentViewController:nav animated:YES completion:nil];
		    }];
		    UIAction* delAct = [UIAction actionWithTitle:delTitle image:[UIImage systemImageNamed:@"trash"] identifier:nil handler:^(UIAction* a) {
			    CasioIpadModelGridViewController* strongSelf = weakSelf;
			    if (!strongSelf) return;
			    NSString* confirmTitle = LocalizedSheetString(nullptr, "Delete Model?", "Xóa máy tính?", "删除机型？", "モデルを削除しますか？", "모델을 삭제할까요?", "Удалить модель?", "Supprimer le modèle ?", "Modell löschen?", "¿Eliminar modelo?");
			    NSString* modelName = [NSString stringWithUTF8String:m.name.c_str()] ?: @"Model";
			    UIAlertController* alert = [UIAlertController alertControllerWithTitle:confirmTitle message:modelName preferredStyle:UIAlertControllerStyleAlert];
			    NSString* cancelTitle = LocalizedSheetString(nullptr, "Cancel", "Hủy", "取消", "キャンセル", "취소", "Отмена", "Annuler", "Abbrechen", "Cancelar");
			    [alert addAction:[UIAlertAction actionWithTitle:cancelTitle style:UIAlertActionStyleCancel handler:nil]];
			    [alert addAction:[UIAlertAction actionWithTitle:delTitle style:UIAlertActionStyleDestructive handler:^(UIAlertAction* _Nonnull act) {
				    if (casioemu::ios::g_browserCallbacks.deleteModel) casioemu::ios::g_browserCallbacks.deleteModel(m.path);
				    CasioIpadModelGridViewController* s2 = weakSelf;
				    if (s2) [s2 reloadModelList];
			    }]];
			    [strongSelf presentViewController:alert animated:YES completion:nil];
		    }];
		    delAct.attributes = UIMenuElementAttributesDestructive;
		    return [UIMenu menuWithTitle:@"" children:@[launchAct, editAct, exportAct, delAct]];
	    }];
}

- (BOOL)dropInteraction:(UIDropInteraction*)interaction canHandleSession:(id<UIDropSession>)session {
	return session.items.count > 0;
}

- (UIDropProposal*)dropInteraction:(UIDropInteraction*)interaction sessionDidUpdate:(id<UIDropSession>)session {
	return [[UIDropProposal alloc] initWithDropOperation:UIDropOperationCopy];
}

- (void)dropInteraction:(UIDropInteraction*)interaction performDrop:(id<UIDropSession>)session {
	for (UIDragItem* item in session.items) {
		NSItemProvider* provider = item.itemProvider;
		if ([provider hasItemConformingToTypeIdentifier:UTTypeFolder.identifier]) {
			[provider loadFileRepresentationForTypeIdentifier:UTTypeFolder.identifier completionHandler:^(NSURL* _Nullable url, NSError* _Nullable error) {
				if (!url) return;
				NSString* docs = [NSString stringWithUTF8String:casioemu::ios::GetDocumentsPath().c_str()];
				NSString* importsDir = [docs stringByAppendingPathComponent:@"imports"];
				[[NSFileManager defaultManager] createDirectoryAtPath:importsDir withIntermediateDirectories:YES attributes:nil error:nil];
				NSString* destPath = [importsDir stringByAppendingPathComponent:url.lastPathComponent ?: @"dropped_model"];
				[[NSFileManager defaultManager] removeItemAtPath:destPath error:nil];
				if ([[NSFileManager defaultManager] copyItemAtPath:url.path toPath:destPath error:nil]) {
					dispatch_async(dispatch_get_main_queue(), ^{
						if (casioemu::ios::g_browserCallbacks.importFolderAtPath) {
							casioemu::ios::g_browserCallbacks.importFolderAtPath(std::string([destPath UTF8String]));
						}
					});
				}
			}];
		} else if ([provider hasItemConformingToTypeIdentifier:UTTypeItem.identifier]) {
			[provider loadFileRepresentationForTypeIdentifier:UTTypeItem.identifier completionHandler:^(NSURL* _Nullable url, NSError* _Nullable error) {
				if (!url) return;
				NSString* docs = [NSString stringWithUTF8String:casioemu::ios::GetDocumentsPath().c_str()];
				NSString* importsDir = [docs stringByAppendingPathComponent:@"imports"];
				[[NSFileManager defaultManager] createDirectoryAtPath:importsDir withIntermediateDirectories:YES attributes:nil error:nil];
				NSString* destPath = [importsDir stringByAppendingPathComponent:url.lastPathComponent ?: @"dropped_package.package"];
				[[NSFileManager defaultManager] removeItemAtPath:destPath error:nil];
				if ([[NSFileManager defaultManager] copyItemAtPath:url.path toPath:destPath error:nil]) {
					dispatch_async(dispatch_get_main_queue(), ^{
						if (casioemu::ios::g_browserCallbacks.importPackageAtPath) {
							casioemu::ios::g_browserCallbacks.importPackageAtPath(std::string([destPath UTF8String]));
						}
					});
				}
			}];
		}
	}
}
@end

@interface CasioIpadSidebarViewController : UITableViewController
@property (nonatomic, weak) CasioIpadModelGridViewController* gridVC;
- (void)rebuildSidebarItems;
@end

@implementation CasioIpadSidebarViewController {
	NSArray<NSDictionary*>* _hwItems;
}

- (instancetype)init {
	self = [super initWithStyle:UITableViewStyleInsetGrouped];
	return self;
}

- (void)viewDidLoad {
	[super viewDidLoad];
	self.title = @"nX-U8EmuiOS";
	[self rebuildSidebarItems];
	[self.tableView selectRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:0] animated:NO scrollPosition:UITableViewScrollPositionNone];
}

- (void)rebuildSidebarItems {
	NSArray<NSDictionary*>* baseHw = @[
		@{@"title": @"ES", @"filter": @(CasioIpadSidebarFilterES)},
		@{@"title": @"ESP / ESP2nd", @"filter": @(CasioIpadSidebarFilterESP)},
		@{@"title": @"CWX", @"filter": @(CasioIpadSidebarFilterCWX)},
		@{@"title": @"CWII", @"filter": @(CasioIpadSidebarFilterCWII)},
		@{@"title": @"fx-5800P", @"filter": @(CasioIpadSidebarFilterFx5800p)},
		@{@"title": @"TI MathPrint", @"filter": @(CasioIpadSidebarFilterTI)},
		@{@"title": @"TI MultiView", @"filter": @(CasioIpadSidebarFilterTIMV)},
		@{@"title": @"SolarII", @"filter": @(CasioIpadSidebarFilterSolarII)},
		@{@"title": @"EPS6800", @"filter": @(CasioIpadSidebarFilterEPS6800)},
		@{@"title": @"EPS6009", @"filter": @(CasioIpadSidebarFilterEPS6009)},
		@{@"title": @"EPS9500", @"filter": @(CasioIpadSidebarFilterEPS9500)},
		@{@"title": @"EPS6800_W192", @"filter": @(CasioIpadSidebarFilterEPS6800W192)}
	];
	NSMutableArray<NSDictionary*>* nonEmpty = [NSMutableArray array];
	NSMutableArray<NSDictionary*>* empty = [NSMutableArray array];
	for (NSDictionary* item in baseHw) {
		CasioIpadSidebarFilter f = static_cast<CasioIpadSidebarFilter>([item[@"filter"] integerValue]);
		NSInteger cnt = self.gridVC ? [self.gridVC countForFilter:f] : 0;
		NSDictionary* entry = @{@"title": item[@"title"], @"filter": item[@"filter"], @"count": @(cnt)};
		if (cnt > 0) [nonEmpty addObject:entry];
		else [empty addObject:entry];
	}
	[nonEmpty addObjectsFromArray:empty];
	_hwItems = [nonEmpty copy];
	if (self.isViewLoaded) {
		NSIndexPath* sel = self.tableView.indexPathForSelectedRow;
		[self.tableView reloadData];
		if (sel) [self.tableView selectRowAtIndexPath:sel animated:NO scrollPosition:UITableViewScrollPositionNone];
	}
}

- (NSInteger)numberOfSectionsInTableView:(UITableView*)tableView {
	return 2;
}

- (NSString*)tableView:(UITableView*)tableView titleForHeaderInSection:(NSInteger)section {
	return (section == 0) ? @"Library" : @"Hardware";
}

- (NSInteger)tableView:(UITableView*)tableView numberOfRowsInSection:(NSInteger)section {
	return (section == 0) ? 4 : static_cast<NSInteger>(_hwItems.count);
}

- (UITableViewCell*)tableView:(UITableView*)tableView cellForRowAtIndexPath:(NSIndexPath*)indexPath {
	static NSString* cellId = @"CasioIpadSidebarCell";
	UITableViewCell* cell = [tableView dequeueReusableCellWithIdentifier:cellId];
	if (!cell) {
		cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:cellId];
	}
	NSString* title = @"";
	NSString* icon = @"square.grid.2x2";
	NSInteger cnt = 0;
	if (indexPath.section == 0) {
		switch (indexPath.row) {
			case 0: title = @"All Models"; icon = @"square.grid.2x2"; break;
			case 1: title = @"Recently Used"; icon = @"clock"; break;
			case 2: title = @"Real HW"; icon = @"cpu"; break;
			case 3: title = @"Emu"; icon = @"function"; break;
		}
		cnt = self.gridVC ? [self.gridVC countForFilter:static_cast<CasioIpadSidebarFilter>(indexPath.row)] : 0;
	} else {
		NSDictionary* item = _hwItems[indexPath.row];
		title = item[@"title"];
		cnt = [item[@"count"] integerValue];
		icon = @"memorychip";
	}
	cell.textLabel.text = title;
	cell.textLabel.textColor = (indexPath.section == 1 && cnt == 0) ? [UIColor secondaryLabelColor] : [UIColor labelColor];
	cell.detailTextLabel.text = [NSString stringWithFormat:@"%ld", (long)cnt];
	cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
	cell.imageView.image = [UIImage systemImageNamed:icon];
	return cell;
}

- (void)tableView:(UITableView*)tableView didSelectRowAtIndexPath:(NSIndexPath*)indexPath {
	if (indexPath.section == 0) {
		self.gridVC.activeFilter = static_cast<CasioIpadSidebarFilter>(indexPath.row);
	} else {
		NSDictionary* item = _hwItems[indexPath.row];
		self.gridVC.activeFilter = static_cast<CasioIpadSidebarFilter>([item[@"filter"] integerValue]);
	}
	if (self.splitViewController.isCollapsed) {
		[self.splitViewController showColumn:UISplitViewControllerColumnSecondary];
	}
}
@end

@interface CasioIpadBrowserSplitViewController : UISplitViewController <UISplitViewControllerDelegate>
@property (nonatomic, strong) CasioIpadModelGridViewController* gridVC;
@end

@implementation CasioIpadBrowserSplitViewController
- (UISplitViewControllerColumn)splitViewController:(UISplitViewController*)svc topColumnForCollapsingToProposedTopColumn:(UISplitViewControllerColumn)proposedTopColumn {
	return UISplitViewControllerColumnSecondary;
}
- (NSArray<UIKeyCommand*>*)keyCommands {
	UIKeyCommand* findCmd = [UIKeyCommand keyCommandWithInput:@"f" modifierFlags:UIKeyModifierCommand action:@selector(onCmdSearch)];
	findCmd.discoverabilityTitle = @"Search Models";
	UIKeyCommand* importCmd = [UIKeyCommand keyCommandWithInput:@"n" modifierFlags:UIKeyModifierCommand action:@selector(onCmdImport)];
	importCmd.discoverabilityTitle = @"Import Package";
	UIKeyCommand* reloadCmd = [UIKeyCommand keyCommandWithInput:@"r" modifierFlags:UIKeyModifierCommand action:@selector(onCmdReload)];
	reloadCmd.discoverabilityTitle = @"Refresh Models";
	UIKeyCommand* onlineCmd = [UIKeyCommand keyCommandWithInput:@"i" modifierFlags:UIKeyModifierCommand action:@selector(onCmdOnline)];
	onlineCmd.discoverabilityTitle = @"Online Models";
	UIKeyCommand* settingsCmd = [UIKeyCommand keyCommandWithInput:@"," modifierFlags:UIKeyModifierCommand action:@selector(onCmdSettings)];
	settingsCmd.discoverabilityTitle = @"Settings";
	return @[findCmd, importCmd, reloadCmd, onlineCmd, settingsCmd];
}

- (void)onCmdSearch { [self.gridVC focusSearch]; }
- (void)onCmdImport { if (casioemu::ios::g_browserCallbacks.importModel) casioemu::ios::g_browserCallbacks.importModel(); }
- (void)onCmdReload { if (casioemu::ios::g_browserCallbacks.reloadModels) casioemu::ios::g_browserCallbacks.reloadModels(); }
- (void)onCmdOnline { [self.gridVC onTapOnline]; }
- (void)onCmdSettings { [self.gridVC onTapSettings:nil]; }
@end

@interface CasioIpadSplitHostViewController : UIViewController
@property (nonatomic, strong) CasioIpadBrowserSplitViewController* splitVC;
@end

@implementation CasioIpadSplitHostViewController
- (void)viewDidLoad {
	[super viewDidLoad];
	if (self.splitVC) {
		[self addChildViewController:self.splitVC];
		self.splitVC.view.frame = self.view.bounds;
		self.splitVC.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
		[self.view addSubview:self.splitVC.view];
		[self.splitVC didMoveToParentViewController:self];
	}
}

- (void)viewWillLayoutSubviews {
	[super viewWillLayoutSubviews];
	if (!self.splitVC) return;
	BOOL wide = self.view.bounds.size.width >= 500.0;
	UITraitCollection* overrideTC = wide
	    ? [UITraitCollection traitCollectionWithHorizontalSizeClass:UIUserInterfaceSizeClassRegular]
	    : nil;
	[self setOverrideTraitCollection:overrideTC forChildViewController:self.splitVC];
}

- (NSArray<UIKeyCommand*>*)keyCommands {
	return [self.splitVC keyCommands];
}
@end

@interface CasioToolPillTarget : NSObject
- (void)onTapPill:(id)sender;
- (void)onTapMenu:(id)sender;
- (void)onTapIpadDock:(id)sender;
- (void)onTapIpadPause:(id)sender;
- (void)onTapIpadSpeed:(id)sender;
- (void)onTapIpadReset:(id)sender;
- (void)onTapIpadShot:(id)sender;
@end

@implementation CasioToolPillTarget
- (void)onTapPill:(id)sender {
	UIWindow* keyWindow = casioemu::ios::FindKeyUIWindow();
	if (!keyWindow || !keyWindow.rootViewController)
		return;
	UIViewController* rootVC = keyWindow.rootViewController;
	while (rootVC.presentedViewController) {
		rootVC = rootVC.presentedViewController;
	}
	CasioToolSheetViewController* sheetVC = [[CasioToolSheetViewController alloc] init];
	UINavigationController* nav = [[UINavigationController alloc] initWithRootViewController:sheetVC];
	if (casioemu::ios::IsIpad() && [sender isKindOfClass:[UIView class]]) {
		nav.modalPresentationStyle = UIModalPresentationPopover;
		nav.preferredContentSize = CGSizeMake(360.0, 520.0);
		UIView* anchor = (UIView*)sender;
		nav.popoverPresentationController.sourceView = anchor;
		nav.popoverPresentationController.sourceRect = anchor.bounds;
		nav.popoverPresentationController.permittedArrowDirections = UIPopoverArrowDirectionUp;
	} else if (@available(iOS 15.0, *)) {
		UISheetPresentationController* sheet = nav.sheetPresentationController;
		if (sheet) {
			sheet.detents = @[
				[UISheetPresentationControllerDetent mediumDetent],
				[UISheetPresentationControllerDetent largeDetent]
			];
			sheet.prefersGrabberVisible = YES;
			sheet.preferredCornerRadius = 20.0;
		}
	}
	[rootVC presentViewController:nav animated:YES completion:nil];
}
- (void)onTapMenu:(id)sender {
	if (casioemu::ios::g_toolCallbacks.returnToMenu) {
		casioemu::ios::g_toolCallbacks.returnToMenu();
	}
}
- (void)onTapIpadDock:(id)sender {
	casioemu::ios::SetIpadCalcDockMode((casioemu::ios::GetIpadCalcDockMode() + 1) % 3);
	casioemu::ios::RefreshIpadQuickPill();
}
- (void)onTapIpadPause:(id)sender {
	if (casioemu::ios::g_toolCallbacks.togglePause) casioemu::ios::g_toolCallbacks.togglePause();
	casioemu::ios::RefreshIpadQuickPill();
}
- (void)onTapIpadSpeed:(id)sender {
	if (casioemu::ios::g_toolCallbacks.cycleSpeedMode) casioemu::ios::g_toolCallbacks.cycleSpeedMode();
	casioemu::ios::RefreshIpadQuickPill();
}
- (void)onTapIpadReset:(id)sender {
	if (casioemu::ios::g_toolCallbacks.resetEmulator) casioemu::ios::g_toolCallbacks.resetEmulator();
}
- (void)onTapIpadShot:(id)sender {
	if (casioemu::ios::g_toolCallbacks.takeScreenshot) casioemu::ios::g_toolCallbacks.takeScreenshot();
}
@end


namespace casioemu::ios {

static CasioToolPillTarget* g_toolPillTarget = nil;

bool IsIpad() {
	EnsureIpadPrefsLoaded();
	return g_useIpadUi.load(std::memory_order_relaxed);
}

static void SetUseIpadUi(bool enabled) {
	EnsureIpadPrefsLoaded();
	g_useIpadUi.store(enabled, std::memory_order_relaxed);
	dispatch_async(dispatch_get_main_queue(), ^{
		[[NSUserDefaults standardUserDefaults] setBool:enabled forKey:@"CasioUseIpadUI"];
	});
}

float GetIpadSplitRatio() {
	EnsureIpadPrefsLoaded();
	return g_ipadSplitRatio.load(std::memory_order_relaxed);
}

void SetIpadSplitRatio(float ratio) {
	EnsureIpadPrefsLoaded();
	const float clamped = (ratio <= 0.05f) ? 0.0f : std::clamp(ratio, 0.25f, 0.60f);
	g_ipadSplitRatio.store(clamped, std::memory_order_relaxed);
	dispatch_async(dispatch_get_main_queue(), ^{
		[[NSUserDefaults standardUserDefaults] setFloat:clamped forKey:@"CasioIpadSplitRatio"];
	});
}

int GetIpadCalcDockMode() {
	EnsureIpadPrefsLoaded();
	return g_ipadCalcDockMode.load(std::memory_order_relaxed);
}

void SetIpadCalcDockMode(int mode) {
	EnsureIpadPrefsLoaded();
	const int normalized = (mode >= 0 && mode <= 2) ? mode : 0;
	g_ipadCalcDockMode.store(normalized, std::memory_order_relaxed);
	dispatch_async(dispatch_get_main_queue(), ^{
		[[NSUserDefaults standardUserDefaults] setInteger:normalized forKey:@"CasioIpadCalcDockMode"];
	});
}

void UpdateIpadStudioSplitOverlay(bool studioActive) {
	if (!IsIpad()) return;
	const bool prev = g_lastIpadStudioActive.exchange(studioActive, std::memory_order_relaxed);
	if (prev == studioActive && g_ipadSplitDivider != nil) return;
	dispatch_async(dispatch_get_main_queue(), ^{
		if (!studioActive) {
			if (g_ipadSplitDivider) {
				[g_ipadSplitDivider removeFromSuperview];
				g_ipadSplitDivider = nil;
			}
			return;
		}
		if (g_ipadDividerDragging.load(std::memory_order_relaxed)) return;
		UIWindow* keyWindow = FindKeyUIWindow();
		if (!keyWindow || !keyWindow.rootViewController || !keyWindow.rootViewController.view) return;
		UIView* hostView = keyWindow.rootViewController.view;
		if (!g_ipadSplitDivider) {
			g_ipadSplitDivider = [[CasioIpadSplitDividerView alloc] initWithFrame:CGRectMake(0, 0, 24.0, hostView.bounds.size.height)];
			[hostView addSubview:g_ipadSplitDivider];
		}
		UIEdgeInsets safe = hostView.safeAreaInsets;
		CGFloat safeW = MAX(240.0, hostView.bounds.size.width - safe.left - safe.right);
		CGFloat x = safe.left + safeW * GetIpadSplitRatio();
		CGFloat y = safe.top + 44.0;
		CGFloat h = MAX(120.0, hostView.bounds.size.height - y - safe.bottom - 12.0);
		g_ipadSplitDivider.frame = CGRectMake(x - 12.0, y, 24.0, h);
		[hostView bringSubviewToFront:g_ipadSplitDivider];
	});
}

void RefreshIpadQuickPill() {
	dispatch_async(dispatch_get_main_queue(), ^{
		UIImageSymbolConfiguration* cfg = [UIImageSymbolConfiguration configurationWithPointSize:14.0 weight:UIImageSymbolWeightSemibold];
		if (g_ipadPauseButton) {
			const bool paused = g_toolCallbacks.isPaused ? g_toolCallbacks.isPaused() : false;
			NSString* pauseSym = paused ? @"play.fill" : @"pause.fill";
			[g_ipadPauseButton setImage:[UIImage systemImageNamed:pauseSym withConfiguration:cfg] forState:UIControlStateNormal];
			g_ipadPauseButton.tintColor = paused ? [UIColor systemOrangeColor] : nil;
		}
		if (g_ipadDockButton) {
			const int mode = GetIpadCalcDockMode();
			NSString* dockSym = (mode == 1) ? @"rectangle.lefthalf.inset.filled"
			                  : (mode == 2) ? @"rectangle.righthalf.inset.filled"
			                                : @"rectangle.center.inset.filled";
			[g_ipadDockButton setImage:[UIImage systemImageNamed:dockSym withConfiguration:cfg] forState:UIControlStateNormal];
		}
		if (g_ipadSpeedButton) {
			const int spd = g_toolCallbacks.getSpeedMode ? g_toolCallbacks.getSpeedMode() : 0;
			NSString* spdTitle = (spd == 2) ? @"4x" : ((spd == 1) ? @"2x" : @"1x");
			[g_ipadSpeedButton setTitle:spdTitle forState:UIControlStateNormal];
			g_ipadSpeedButton.tintColor = (spd == 2) ? [UIColor systemRedColor]
			                            : (spd == 1) ? [UIColor systemOrangeColor]
			                                         : [UIColor labelColor];
		}
	});
}

void ShowNativeToolPill(const NativeToolMenuCallbacks& callbacks) {
	g_toolCallbacks = callbacks;
	@autoreleasepool {
		dispatch_async(dispatch_get_main_queue(), ^{
			if (g_nativeToolPillContainer) {
				[g_nativeToolPillContainer removeFromSuperview];
				g_nativeToolPillContainer = nil;
			}
			if (g_nativeMenuPillContainer) {
				[g_nativeMenuPillContainer removeFromSuperview];
				g_nativeMenuPillContainer = nil;
			}
			g_ipadPauseButton = nil;
			g_ipadDockButton = nil;
			g_ipadSpeedButton = nil;
			if (g_ipadQuickPillContainer) {
				[g_ipadQuickPillContainer removeFromSuperview];
				g_ipadQuickPillContainer = nil;
			}
			if (g_ipadSplitDivider) {
				[g_ipadSplitDivider removeFromSuperview];
				g_ipadSplitDivider = nil;
			}
			g_lastIpadStudioActive.store(false, std::memory_order_relaxed);
			UIWindow* keyWindow = FindKeyUIWindow();
			if (!keyWindow || !keyWindow.rootViewController || !keyWindow.rootViewController.view)
				return;

			if (!g_toolPillTarget) {
				g_toolPillTarget = [[CasioToolPillTarget alloc] init];
			}

			UIView* hostView = keyWindow.rootViewController.view;
			auto makePill = ^UIVisualEffectView*(NSString* symbolName, SEL action) {
				UIVisualEffect* effect = nil;
				BOOL useLiquidGlass = NO;
#if defined(__IPHONE_26_0) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
				if (@available(iOS 26.0, *)) {
					UIGlassEffect* glass = [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];
					glass.interactive = YES;
					effect = glass;
					useLiquidGlass = YES;
				}
#endif
				if (!effect) {
					effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterial];
				}
				UIVisualEffectView* pill = [[UIVisualEffectView alloc] initWithEffect:effect];
				pill.translatesAutoresizingMaskIntoConstraints = NO;
				if (useLiquidGlass) {
#if defined(__IPHONE_26_0) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
					if (@available(iOS 26.0, *)) {
						pill.cornerConfiguration = [UICornerConfiguration capsuleConfiguration];
					}
#endif
				} else {
					pill.layer.cornerRadius = 18.0;
					pill.clipsToBounds = YES;
					pill.layer.borderWidth = 0.5;
					pill.layer.borderColor = [[UIColor separatorColor] colorWithAlphaComponent:0.35].CGColor;
				}

				UIButton* btn = [UIButton buttonWithType:UIButtonTypeSystem];
				btn.translatesAutoresizingMaskIntoConstraints = NO;
				if (useLiquidGlass) {
					btn.tintColor = [UIColor labelColor];
				}
				UIImageSymbolConfiguration* cfg = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightSemibold];
				UIImage* icon = [UIImage systemImageNamed:symbolName withConfiguration:cfg];
				[btn setImage:icon forState:UIControlStateNormal];
				[btn addTarget:g_toolPillTarget action:action forControlEvents:UIControlEventTouchUpInside];

				[pill.contentView addSubview:btn];
				[hostView addSubview:pill];

				[NSLayoutConstraint activateConstraints:@[
					[btn.topAnchor constraintEqualToAnchor:pill.contentView.topAnchor],
					[btn.bottomAnchor constraintEqualToAnchor:pill.contentView.bottomAnchor],
					[btn.leadingAnchor constraintEqualToAnchor:pill.contentView.leadingAnchor],
					[btn.trailingAnchor constraintEqualToAnchor:pill.contentView.trailingAnchor],
					[pill.widthAnchor constraintEqualToConstant:36.0],
					[pill.heightAnchor constraintEqualToConstant:36.0]
				]];
				return pill;
			};

			UIVisualEffectView* toolPill = makePill(@"slider.horizontal.3", @selector(onTapPill:));
			UIVisualEffectView* menuPill = makePill(@"chevron.backward", @selector(onTapMenu:));

			[NSLayoutConstraint activateConstraints:@[
				[toolPill.topAnchor constraintEqualToAnchor:hostView.safeAreaLayoutGuide.topAnchor constant:6.0],
				[toolPill.trailingAnchor constraintEqualToAnchor:hostView.safeAreaLayoutGuide.trailingAnchor constant:-12.0],
				[menuPill.topAnchor constraintEqualToAnchor:hostView.safeAreaLayoutGuide.topAnchor constant:6.0],
				[menuPill.leadingAnchor constraintEqualToAnchor:hostView.safeAreaLayoutGuide.leadingAnchor constant:12.0]
			]];

			g_ipadPauseButton = nil;
			g_ipadDockButton = nil;
			g_ipadSpeedButton = nil;
			if (g_ipadQuickPillContainer) {
				[g_ipadQuickPillContainer removeFromSuperview];
				g_ipadQuickPillContainer = nil;
			}
			if (IsIpad()) {
				UIVisualEffect* qEffect = nil;
				BOOL qGlass = NO;
#if defined(__IPHONE_26_0) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
				if (@available(iOS 26.0, *)) {
					UIGlassEffect* glass = [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];
					glass.interactive = YES;
					qEffect = glass;
					qGlass = YES;
				}
#endif
				if (!qEffect) {
					qEffect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterial];
				}
				UIVisualEffectView* qPill = [[UIVisualEffectView alloc] initWithEffect:qEffect];
				qPill.translatesAutoresizingMaskIntoConstraints = NO;
				if (qGlass) {
#if defined(__IPHONE_26_0) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
					if (@available(iOS 26.0, *)) {
						qPill.cornerConfiguration = [UICornerConfiguration capsuleConfiguration];
					}
#endif
				} else {
					qPill.layer.cornerRadius = 18.0;
					qPill.clipsToBounds = YES;
					qPill.layer.borderWidth = 0.5;
					qPill.layer.borderColor = [[UIColor separatorColor] colorWithAlphaComponent:0.35].CGColor;
				}
				UIStackView* stack = [[UIStackView alloc] init];
				stack.axis = UILayoutConstraintAxisHorizontal;
				stack.spacing = 4.0;
				stack.translatesAutoresizingMaskIntoConstraints = NO;
				auto addQuickBtn = ^UIButton*(NSString* sym, SEL sel) {
					UIButton* b = [UIButton buttonWithType:UIButtonTypeSystem];
					if (qGlass) b.tintColor = [UIColor labelColor];
					UIImageSymbolConfiguration* c = [UIImageSymbolConfiguration configurationWithPointSize:14.0 weight:UIImageSymbolWeightSemibold];
					[b setImage:[UIImage systemImageNamed:sym withConfiguration:c] forState:UIControlStateNormal];
					[b addTarget:g_toolPillTarget action:sel forControlEvents:UIControlEventTouchUpInside];
					[b.widthAnchor constraintEqualToConstant:32.0].active = YES;
					[b.heightAnchor constraintEqualToConstant:32.0].active = YES;
					[stack addArrangedSubview:b];
					return b;
				};
				g_ipadDockButton = addQuickBtn(@"rectangle.center.inset.filled", @selector(onTapIpadDock:));
				g_ipadPauseButton = addQuickBtn(@"pause.fill", @selector(onTapIpadPause:));
				{
					UIButton* sb = [UIButton buttonWithType:UIButtonTypeSystem];
					sb.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightBold];
					[sb setTitle:@"1x" forState:UIControlStateNormal];
					[sb addTarget:g_toolPillTarget action:@selector(onTapIpadSpeed:) forControlEvents:UIControlEventTouchUpInside];
					[sb.widthAnchor constraintEqualToConstant:32.0].active = YES;
					[sb.heightAnchor constraintEqualToConstant:32.0].active = YES;
					[stack addArrangedSubview:sb];
					g_ipadSpeedButton = sb;
				}
				addQuickBtn(@"arrow.counterclockwise", @selector(onTapIpadReset:));
				addQuickBtn(@"camera.fill", @selector(onTapIpadShot:));
				RefreshIpadQuickPill();
				[qPill.contentView addSubview:stack];
				[hostView addSubview:qPill];
				[NSLayoutConstraint activateConstraints:@[
					[stack.topAnchor constraintEqualToAnchor:qPill.contentView.topAnchor constant:2.0],
					[stack.bottomAnchor constraintEqualToAnchor:qPill.contentView.bottomAnchor constant:-2.0],
					[stack.leadingAnchor constraintEqualToAnchor:qPill.contentView.leadingAnchor constant:6.0],
					[stack.trailingAnchor constraintEqualToAnchor:qPill.contentView.trailingAnchor constant:-6.0],
					[qPill.centerYAnchor constraintEqualToAnchor:toolPill.centerYAnchor],
					[qPill.trailingAnchor constraintEqualToAnchor:toolPill.leadingAnchor constant:-8.0]
				]];
				g_ipadQuickPillContainer = qPill;
			}

			g_nativeToolPillContainer = toolPill;
			g_nativeMenuPillContainer = menuPill;
			FinishScreenTransitionOverlay();
		});
	}
}

void HideNativeToolPill(bool withSlideTransition) {
	@autoreleasepool {
		dispatch_async(dispatch_get_main_queue(), ^{
			if (withSlideTransition) {
				BeginScreenTransitionOverlay(NO);
			}
			if (g_nativeToolPillContainer) {
				[g_nativeToolPillContainer removeFromSuperview];
				g_nativeToolPillContainer = nil;
			}
			if (g_nativeMenuPillContainer) {
				[g_nativeMenuPillContainer removeFromSuperview];
				g_nativeMenuPillContainer = nil;
			}
		});
	}
}


void ShowNativeModelBrowser(const NativeModelBrowserCallbacks& callbacks) {
	g_browserCallbacks = callbacks;
	if (g_browserCallbacks.setDebugOnlineKeys) {
		NSUserDefaults* defs = [NSUserDefaults standardUserDefaults];
		NSString* nsKid = [defs stringForKey:@"CasioOnlineDebugBuildKeyId"] ?: @"";
		NSString* nsKb64 = [defs stringForKey:@"CasioOnlineDebugBuildKeyB64"] ?: @"";
		NSString* nsSkid = [defs stringForKey:@"CasioOnlineDebugServerKeyId"] ?: @"";
		NSString* nsSpk = [defs stringForKey:@"CasioOnlineDebugServerPubKeyB64"] ?: @"";
		if (nsKid.length > 0 || nsKb64.length > 0 || nsSkid.length > 0 || nsSpk.length > 0) {
			g_browserCallbacks.setDebugOnlineKeys(
			    std::string([nsKid UTF8String]),
			    std::string([nsKb64 UTF8String]),
			    std::string([nsSkid UTF8String]),
			    std::string([nsSpk UTF8String]));
		}
	}
	@autoreleasepool {
		dispatch_async(dispatch_get_main_queue(), ^{
			void (^presentBrowser)(void) = ^{
				UIWindow* keyWindow = FindKeyUIWindow();
				if (!keyWindow || !keyWindow.rootViewController)
					return;
				UIViewController* rootVC = keyWindow.rootViewController;
				while (rootVC.presentedViewController) {
					rootVC = rootVC.presentedViewController;
				}
				if (IsIpad()) {
					CasioIpadModelGridViewController* gridVC = [[CasioIpadModelGridViewController alloc] init];
					CasioIpadSidebarViewController* sideVC = [[CasioIpadSidebarViewController alloc] init];
					sideVC.gridVC = gridVC;
					__weak CasioIpadSidebarViewController* weakSide = sideVC;
					gridVC.onModelsUpdated = ^{
						CasioIpadSidebarViewController* strongSide = weakSide;
						if (strongSide) [strongSide rebuildSidebarItems];
					};
					CasioIpadBrowserSplitViewController* splitVC = [[CasioIpadBrowserSplitViewController alloc] initWithStyle:UISplitViewControllerStyleDoubleColumn];
					splitVC.gridVC = gridVC;
					splitVC.delegate = splitVC;
					splitVC.preferredDisplayMode = UISplitViewControllerDisplayModeOneBesideSecondary;
					splitVC.preferredSplitBehavior = UISplitViewControllerSplitBehaviorTile;
					splitVC.presentsWithGesture = YES;
					splitVC.preferredPrimaryColumnWidthFraction = 0.28;
					splitVC.minimumPrimaryColumnWidth = 180.0;
					splitVC.maximumPrimaryColumnWidth = 260.0;
					[splitVC setViewController:sideVC forColumn:UISplitViewControllerColumnPrimary];
					[splitVC setViewController:gridVC forColumn:UISplitViewControllerColumnSecondary];
					CasioIpadSplitHostViewController* hostVC = [[CasioIpadSplitHostViewController alloc] init];
					hostVC.splitVC = splitVC;
					hostVC.modalPresentationStyle = UIModalPresentationFullScreen;
					auto& settings = ThemeManager::Instance().Settings();
					if (settings.followSystemTheme) {
						hostVC.overrideUserInterfaceStyle = UIUserInterfaceStyleUnspecified;
					} else {
						hostVC.overrideUserInterfaceStyle = settings.isDarkMode ? UIUserInterfaceStyleDark : UIUserInterfaceStyleLight;
					}
					g_ipadBrowserSplitController = splitVC;
					g_ipadBrowserHostController = hostVC;
					[rootVC presentViewController:hostVC animated:NO completion:^{
						FinishScreenTransitionOverlay();
					}];
				} else {
					CasioModelBrowserViewController* browserVC = [[CasioModelBrowserViewController alloc] init];
					UINavigationController* nav = [[UINavigationController alloc] initWithRootViewController:browserVC];
					nav.modalPresentationStyle = UIModalPresentationFullScreen;
					g_browserNavController = nav;
					[rootVC presentViewController:nav animated:NO completion:^{
						FinishScreenTransitionOverlay();
					}];
				}
			};
			UIViewController* existing = g_ipadBrowserHostController ?: g_browserNavController;
			g_browserNavController = nil;
			g_ipadBrowserHostController = nil;
			g_ipadBrowserSplitController = nil;
			if (existing) {
				[existing dismissViewControllerAnimated:NO completion:presentBrowser];
			} else {
				presentBrowser();
			}
		});
	}
}

void RefreshNativeOnlineModels() {
	@autoreleasepool {
		dispatch_async(dispatch_get_main_queue(), ^{
			if (!g_onlineNavController) return;
			UIViewController* top = g_onlineNavController.viewControllers.firstObject;
			if ([top isKindOfClass:[CasioOnlineModelsViewController class]]) {
				[(CasioOnlineModelsViewController*)top reloadOnlineState];
			}
		});
	}
}

void RefreshNativeModelBrowser() {
	@autoreleasepool {
		dispatch_async(dispatch_get_main_queue(), ^{
			if (g_ipadBrowserSplitController) {
				[((CasioIpadBrowserSplitViewController*)g_ipadBrowserSplitController).gridVC reloadModelList];
			}
			if (!g_browserNavController)
				return;
			UIViewController* top = g_browserNavController.viewControllers.firstObject;
			if ([top isKindOfClass:[CasioModelBrowserViewController class]]) {
				[(CasioModelBrowserViewController*)top reloadModelList];
			}
		});
	}
}

void PromptPassword(const std::string& title, const std::string& message, std::function<void(const std::string& password)> onSubmit) {
	@autoreleasepool {
		dispatch_async(dispatch_get_main_queue(), ^{
			UIWindow* keyWindow = FindKeyUIWindow();
			if (!keyWindow || !keyWindow.rootViewController)
				return;
			UIViewController* rootVC = keyWindow.rootViewController;
			while (rootVC.presentedViewController) {
				rootVC = rootVC.presentedViewController;
			}
			NSString* defaultHeader = LocalizedSheetString(nullptr, "Enter Decrypt Password", "Nhập mật khẩu giải mã", "输入解密密码", "復号パスワードを入力", "복호화 비밀번호 입력", "Введите пароль расшифровки", "Mot de passe de déchiffrement", "Entschlüsselungspasswort", "Contraseña de descifrado");
			NSString* nsTitle = (!title.empty() ? [NSString stringWithUTF8String:title.c_str()] : nil) ?: defaultHeader;
			NSString* nsMsg = [NSString stringWithUTF8String:message.c_str()] ?: @"";
			UIAlertController* alert = [UIAlertController alertControllerWithTitle:nsTitle message:nsMsg preferredStyle:UIAlertControllerStyleAlert];
			[alert addTextFieldWithConfigurationHandler:^(UITextField* tf) {
				tf.secureTextEntry = YES;
				tf.placeholder = @"Password";
			}];
			[alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
			[alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* _Nonnull action) {
				UITextField* tf = alert.textFields.firstObject;
				std::string pwd = (tf.text && tf.text.length > 0) ? std::string([tf.text UTF8String]) : "";
				if (onSubmit) onSubmit(pwd);
			}]];
			[rootVC presentViewController:alert animated:YES completion:nil];
		});
	}
}

void HideNativeModelBrowser(bool withSlideTransition) {
	@autoreleasepool {
		dispatch_async(dispatch_get_main_queue(), ^{
			if (withSlideTransition) {
				BeginScreenTransitionOverlay(YES);
			}
			g_onlineNavController = nil;
			if (g_browserNavController) {
				[g_browserNavController dismissViewControllerAnimated:!withSlideTransition completion:nil];
				g_browserNavController = nil;
			}
			if (g_ipadBrowserHostController) {
				[g_ipadBrowserHostController dismissViewControllerAnimated:!withSlideTransition completion:nil];
				g_ipadBrowserHostController = nil;
				g_ipadBrowserSplitController = nil;
			}
		});
	}
}

} // namespace casioemu::ios

#endif // TARGET_OS_IPHONE
#endif // __APPLE__
