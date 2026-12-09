#ifdef __APPLE__
#include <TargetConditionals.h>
#include "SysDialog.h"
#include <string>

#if !TARGET_OS_IPHONE
#import <AppKit/AppKit.h>

void SystemDialogs::OpenFileDialog(std::function<void(std::filesystem::path)> callback) {
    @autoreleasepool {
        NSOpenPanel* panel = [NSOpenPanel openPanel];
        [panel setCanChooseFiles:YES];
        [panel setCanChooseDirectories:NO];
        [panel setAllowsMultipleSelection:NO];
        if ([panel runModal] == NSModalResponseOK) {
            NSURL* url = [[panel URLs] objectAtIndex:0];
            callback(std::filesystem::path([[url path] UTF8String]));
        }
    }
}

void SystemDialogs::SaveFileDialog(std::string preferred_name, std::function<void(std::filesystem::path)> callback) {
    @autoreleasepool {
        NSSavePanel* panel = [NSSavePanel savePanel];
        [panel setNameFieldStringValue:[NSString stringWithUTF8String:preferred_name.c_str()]];
        if ([panel runModal] == NSModalResponseOK) {
            NSURL* url = [panel URL];
            callback(std::filesystem::path([[url path] UTF8String]));
        }
    }
}

void SystemDialogs::OpenFolderDialog(std::function<void(std::filesystem::path)> callback) {
    @autoreleasepool {
        NSOpenPanel* panel = [NSOpenPanel openPanel];
        [panel setCanChooseFiles:NO];
        [panel setCanChooseDirectories:YES];
        [panel setAllowsMultipleSelection:NO];
        if ([panel runModal] == NSModalResponseOK) {
            NSURL* url = [[panel URLs] objectAtIndex:0];
            callback(std::filesystem::path([[url path] UTF8String]));
        }
    }
}

void SystemDialogs::SaveFolderDialog(std::function<void(std::filesystem::path)> callback) {
    OpenFolderDialog(callback);
}

#else // TARGET_OS_IPHONE

#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include "IosPlatform.h"

@interface CasioEmuDocumentPickerDelegate : NSObject <UIDocumentPickerDelegate>
@property (nonatomic, copy) void (^completion)(NSURL* _Nullable url);
@end

@implementation CasioEmuDocumentPickerDelegate
- (void)documentPicker:(UIDocumentPickerViewController*)controller didPickDocumentsAtURLs:(NSArray<NSURL*>*)urls {
    if (self.completion) {
        self.completion(urls.firstObject);
        self.completion = nil;
    }
}
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController*)controller {
    if (self.completion) {
        self.completion(nil);
        self.completion = nil;
    }
}
@end

static UIViewController* CasioEmuTopViewController() {
    UIWindow* keyWindow = nil;
    for (UIScene* scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene* windowScene = (UIWindowScene*)scene;
        for (UIWindow* w in windowScene.windows) {
            if (w.isKeyWindow) {
                keyWindow = w;
                break;
            }
        }
        if (keyWindow) break;
        if (windowScene.windows.count > 0) {
            keyWindow = windowScene.windows.firstObject;
        }
    }
    UIViewController* top = keyWindow.rootViewController;
    while (top.presentedViewController) {
        top = top.presentedViewController;
    }
    return top;
}

static NSMutableSet<CasioEmuDocumentPickerDelegate*>* g_activePickerDelegates = nil;

void SystemDialogs::OpenFileDialog(std::function<void(std::filesystem::path)> callback) {
    dispatch_async(dispatch_get_main_queue(), ^{
        @autoreleasepool {
            UIViewController* presenter = CasioEmuTopViewController();
            if (!presenter) return;
            UIDocumentPickerViewController* picker =
                [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeItem] asCopy:YES];
            picker.allowsMultipleSelection = NO;
            if (!g_activePickerDelegates) g_activePickerDelegates = [NSMutableSet set];
            CasioEmuDocumentPickerDelegate* delegate = [[CasioEmuDocumentPickerDelegate alloc] init];
            [g_activePickerDelegates addObject:delegate];
            __weak CasioEmuDocumentPickerDelegate* weakDelegate = delegate;
            delegate.completion = ^(NSURL* _Nullable url) {
                if (weakDelegate) [g_activePickerDelegates removeObject:weakDelegate];
                if (!url) return;
                NSString* docs = [NSString stringWithUTF8String:casioemu::ios::GetDocumentsPath().c_str()];
                NSString* importsDir = [docs stringByAppendingPathComponent:@"imports"];
                [[NSFileManager defaultManager] createDirectoryAtPath:importsDir withIntermediateDirectories:YES attributes:nil error:nil];
                NSString* destPath = [importsDir stringByAppendingPathComponent:url.lastPathComponent ?: @"imported_file"];
                [[NSFileManager defaultManager] removeItemAtPath:destPath error:nil];
                NSError* copyErr = nil;
                if ([[NSFileManager defaultManager] copyItemAtPath:url.path toPath:destPath error:&copyErr]) {
                    callback(std::filesystem::path([destPath UTF8String]));
                } else if (url.path) {
                    callback(std::filesystem::path([url.path UTF8String]));
                }
            };
            picker.delegate = delegate;
            [presenter presentViewController:picker animated:YES completion:nil];
        }
    });
}

void SystemDialogs::SaveFileDialog(std::string preferred_name, std::function<void(std::filesystem::path)> callback) {
    @autoreleasepool {
        std::filesystem::path exportsDir = std::filesystem::path(casioemu::ios::GetDocumentsPath()) / "exports";
        std::error_code ec;
        std::filesystem::create_directories(exportsDir, ec);
        std::filesystem::path filename = std::filesystem::path(preferred_name).filename();
        if (filename.empty()) {
            filename = "export.bin";
        }
        std::filesystem::path target = exportsDir / filename;
        if (std::filesystem::exists(target, ec)) {
            std::string stem = filename.stem().string();
            std::string ext = filename.extension().string();
            for (int n = 1; n < 10000; ++n) {
                std::filesystem::path candidate = exportsDir / (stem + " (" + std::to_string(n) + ")" + ext);
                if (!std::filesystem::exists(candidate, ec)) {
                    target = candidate;
                    break;
                }
            }
        }
        callback(target);
    }
}

void SystemDialogs::OpenFolderDialog(std::function<void(std::filesystem::path)> callback) {
    dispatch_async(dispatch_get_main_queue(), ^{
        @autoreleasepool {
            UIViewController* presenter = CasioEmuTopViewController();
            if (!presenter) return;
            UIDocumentPickerViewController* picker =
                [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeFolder] asCopy:NO];
            picker.allowsMultipleSelection = NO;
            if (!g_activePickerDelegates) g_activePickerDelegates = [NSMutableSet set];
            CasioEmuDocumentPickerDelegate* delegate = [[CasioEmuDocumentPickerDelegate alloc] init];
            [g_activePickerDelegates addObject:delegate];
            __weak CasioEmuDocumentPickerDelegate* weakDelegate = delegate;
            delegate.completion = ^(NSURL* _Nullable url) {
                if (weakDelegate) [g_activePickerDelegates removeObject:weakDelegate];
                if (!url) return;
                BOOL scoped = [url startAccessingSecurityScopedResource];
                NSFileCoordinator* coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
                NSError* coordErr = nil;
                [coordinator coordinateReadingItemAtURL:url options:NSFileCoordinatorReadingWithoutChanges error:&coordErr byAccessor:^(NSURL* newURL) {
                    if (newURL.path) {
                        callback(std::filesystem::path([newURL.path UTF8String]));
                    }
                }];
                if (coordErr && url.path) {
                    callback(std::filesystem::path([url.path UTF8String]));
                }
                if (scoped) {
                    [url stopAccessingSecurityScopedResource];
                }
            };
            picker.delegate = delegate;
            [presenter presentViewController:picker animated:YES completion:nil];
        }
    });
}

void SystemDialogs::SaveFolderDialog(std::function<void(std::filesystem::path)> callback) {
    OpenFolderDialog(callback);
}

#endif // !TARGET_OS_IPHONE
#endif // __APPLE__