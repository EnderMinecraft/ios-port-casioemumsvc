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


bool IsSystemDarkMode() {
	@autoreleasepool {
		if (@available(iOS 13.0, *)) {
			return [UITraitCollection currentTraitCollection].userInterfaceStyle == UIUserInterfaceStyleDark;
		}
		return false;
	}
}

std::string GetSystemUIFontPath() {
	@autoreleasepool {
		NSArray<NSString*>* candidates = @[
			@"/System/Library/Fonts/Core/SFUI.ttf",
			@"/System/Library/Fonts/CoreUI/SFUIRegular.ttf",
			@"/System/Library/Fonts/Core/SFNS.ttf",
			@"/System/Library/Fonts/LanguageSupport/PingFang.ttc"
		];
		NSFileManager* fm = [NSFileManager defaultManager];
		for (NSString* path in candidates) {
			if ([fm isReadableFileAtPath:path]) {
				return std::string([path UTF8String]);
			}
		}
		return "";
	}
}


std::string GetSystemMonoFontPath() {
	@autoreleasepool {
		NSArray<NSString*>* candidates = @[
			@"/System/Library/Fonts/Core/Menlo.ttc",
			@"/System/Library/Fonts/Menlo.ttc",
			@"/System/Library/Fonts/Core/Courier.ttc"
		];
		NSFileManager* fm = [NSFileManager defaultManager];
		for (NSString* path in candidates) {
			if ([fm isReadableFileAtPath:path]) {
				return std::string([path UTF8String]);
			}
		}
		return "";
	}
}

static UIVisualEffectView* g_nativeToolPillContainer = nil;
static UIVisualEffectView* g_nativeMenuPillContainer = nil;
static NativeToolMenuCallbacks g_toolCallbacks;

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

@interface CasioToolSheetViewController : UITableViewController
@end

@implementation CasioToolSheetViewController

- (instancetype)init {
	self = [super initWithStyle:UITableViewStyleInsetGrouped];
	return self;
}

- (void)viewDidLoad {
	[super viewDidLoad];
	self.title = @"Tools";
	self.tableView.rowHeight = 44.0;
	self.tableView.estimatedRowHeight = 44.0;
	self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
	    initWithBarButtonSystemItem:UIBarButtonSystemItemDone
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
	if (section == 0) return @"Controls";
	if (section == 1) return @"Debugger Tools";
	return @"Session";
}

- (NSInteger)tableView:(UITableView*)tableView numberOfRowsInSection:(NSInteger)section {
	if (section == 0) return 4;
	if (section == 1) return static_cast<NSInteger>(casioemu::ios::g_toolCallbacks.toolNames.size());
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

	if (indexPath.section == 0) {
		if (indexPath.row == 0) {
			bool paused = casioemu::ios::g_toolCallbacks.isPaused ? casioemu::ios::g_toolCallbacks.isPaused() : false;
			cell.textLabel.text = paused ? @"Resume Emulation" : @"Pause Emulation";
			cell.imageView.image = [UIImage systemImageNamed:(paused ? @"play.fill" : @"pause.fill")];
		} else if (indexPath.row == 1) {
			int spd = casioemu::ios::g_toolCallbacks.getSpeedMode ? casioemu::ios::g_toolCallbacks.getSpeedMode() : 0;
			cell.textLabel.text = (spd == 2) ? @"Speed: 4x" : ((spd == 1) ? @"Speed: 2x" : @"Speed: 1x");
			cell.imageView.image = [UIImage systemImageNamed:@"hare.fill"];
		} else if (indexPath.row == 2) {
			cell.textLabel.text = @"Reset Calculator";
			cell.imageView.image = [UIImage systemImageNamed:@"arrow.counterclockwise"];
		} else {
			cell.textLabel.text = @"Screenshot & Share";
			cell.imageView.image = [UIImage systemImageNamed:@"camera.fill"];
		}
	} else if (indexPath.section == 1) {
		int idx = static_cast<int>(indexPath.row);
		if (idx >= 0 && idx < static_cast<int>(casioemu::ios::g_toolCallbacks.toolNames.size())) {
			cell.textLabel.text = [NSString stringWithUTF8String:casioemu::ios::g_toolCallbacks.toolNames[idx].c_str()] ?: @"Tool";
			bool isOpen = casioemu::ios::g_toolCallbacks.isToolOpen ? casioemu::ios::g_toolCallbacks.isToolOpen(idx) : false;
			cell.accessoryType = isOpen ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
		}
	} else {
		if (indexPath.row == 0) {
			cell.textLabel.text = @"Close All Windows";
			cell.imageView.image = [UIImage systemImageNamed:@"xmark.square"];
		} else {
			cell.textLabel.text = @"Return to Model Menu";
			cell.textLabel.textColor = [UIColor systemRedColor];
			cell.imageView.tintColor = [UIColor systemRedColor];
			cell.imageView.image = [UIImage systemImageNamed:@"rectangle.portrait.and.arrow.right"];
		}
	}
	return cell;
}

- (void)tableView:(UITableView*)tableView didSelectRowAtIndexPath:(NSIndexPath*)indexPath {
	[tableView deselectRowAtIndexPath:indexPath animated:YES];
	if (indexPath.section == 0) {
		if (indexPath.row == 0 && casioemu::ios::g_toolCallbacks.togglePause) {
			casioemu::ios::g_toolCallbacks.togglePause();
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
	} else if (indexPath.section == 1) {
		int idx = static_cast<int>(indexPath.row);
		if (casioemu::ios::g_toolCallbacks.toggleTool) {
			casioemu::ios::g_toolCallbacks.toggleTool(idx);
		}
		[tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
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

@interface CasioToolPillTarget : NSObject
- (void)onTapPill:(id)sender;
- (void)onTapMenu:(id)sender;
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
	[rootVC presentViewController:nav animated:YES completion:nil];
}
- (void)onTapMenu:(id)sender {
	if (casioemu::ios::g_toolCallbacks.returnToMenu) {
		casioemu::ios::g_toolCallbacks.returnToMenu();
	}
}
@end


namespace casioemu::ios {

static CasioToolPillTarget* g_toolPillTarget = nil;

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
			UIWindow* keyWindow = FindKeyUIWindow();
			if (!keyWindow || !keyWindow.rootViewController || !keyWindow.rootViewController.view)
				return;

			if (!g_toolPillTarget) {
				g_toolPillTarget = [[CasioToolPillTarget alloc] init];
			}

			UIView* hostView = keyWindow.rootViewController.view;
			auto makePill = ^(NSString* symbolName, SEL action) -> UIVisualEffectView* {
				UIBlurEffect* blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterial];
				UIVisualEffectView* pill = [[UIVisualEffectView alloc] initWithEffect:blur];
				pill.translatesAutoresizingMaskIntoConstraints = NO;
				pill.layer.cornerRadius = 18.0;
				pill.clipsToBounds = YES;
				pill.layer.borderWidth = 0.5;
				pill.layer.borderColor = [[UIColor separatorColor] colorWithAlphaComponent:0.35].CGColor;

				UIButton* btn = [UIButton buttonWithType:UIButtonTypeSystem];
				btn.translatesAutoresizingMaskIntoConstraints = NO;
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

			g_nativeToolPillContainer = toolPill;
			g_nativeMenuPillContainer = menuPill;
		});
	}
}

void HideNativeToolPill() {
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
		});
	}
}

} // namespace casioemu::ios

#endif // TARGET_OS_IPHONE
#endif // __APPLE__
