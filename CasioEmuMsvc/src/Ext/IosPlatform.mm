#if defined(__APPLE__)
#include <TargetConditionals.h>
#if TARGET_OS_IPHONE

#include "IosPlatform.h"
#include "Localization.h"
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreText/CoreText.h>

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


std::string GetSystemCJKFontPath(const std::string& preference) {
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
					CFRelease(url);
					if (path && [[NSFileManager defaultManager] isReadableFileAtPath:path]) {
						CFRelease(fallbackFont);
						CFRelease(baseFont);
						return std::string([path UTF8String]);
					}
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

@interface CasioToolSheetViewController : UITableViewController
@end

@implementation CasioToolSheetViewController

- (instancetype)init {
	self = [super initWithStyle:UITableViewStyleInsetGrouped];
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

- (NSInteger)numberOfSectionsInTableView:(UITableView*)tableView {
	return 3;
}

- (NSString*)tableView:(UITableView*)tableView titleForHeaderInSection:(NSInteger)section {
	if (section == 0)
		return LocalizedSheetString(nullptr, "Controls", "Điều khiển", "控制", "コントロール", "제어", "Управление", "Contrôles", "Steuerung", "Controles");
	if (section == 1)
		return LocalizedSheetString(nullptr, "Debugger Tools", "Công cụ gỡ lỗi", "调试工具", "デバッグツール", "디버거 도구", "Инструменты отладки", "Outils de débogage", "Debugger-Werkzeuge", "Herramientas de depuración");
	return LocalizedSheetString(nullptr, "Session", "Phiên", "会话", "セッション", "세션", "Сеанс", "Session", "Sitzung", "Sesión");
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
	} else if (indexPath.section == 1) {
		int idx = static_cast<int>(indexPath.row);
		if (idx >= 0 && idx < static_cast<int>(casioemu::ios::g_toolCallbacks.toolNames.size())) {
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
