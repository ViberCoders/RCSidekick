// RCSidekick: extra actions for RemoteCompanion, run inside SpringBoard.
// The add-on file posts a Darwin notification for each action.
#import <UIKit/UIKit.h>
#import <notify.h>
#import <sys/socket.h>
#import <sys/un.h>
#import <signal.h>
#import "Names.h"

@interface SBApplication : NSObject
- (NSString *)bundleIdentifier;
@end
@interface UIApplication (RCSidekick)
- (SBApplication *)_accessibilityFrontMostApplication;
- (BOOL)launchApplicationWithIdentifier:(NSString *)identifier suspended:(BOOL)suspended;
@end
@interface LSApplicationProxy : NSObject
+ (instancetype)applicationProxyForIdentifier:(NSString *)identifier;
- (NSURL *)dataContainerURL;
@end

// Runs a RemoteCompanion command over its local socket, as rc-client does.
static void RCCommand(NSString *command) {
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return;
    struct sockaddr_un address = { 0 };
    address.sun_family = AF_UNIX;
    strlcpy(address.sun_path, "/var/mobile/Documents/rc.sock", sizeof(address.sun_path));
    NSData *data = [command dataUsingEncoding:NSUTF8StringEncoding];
    if (connect(fd, (struct sockaddr *)&address, sizeof(address)) == 0 &&
        write(fd, data.bytes, data.length) == (ssize_t)data.length) {
        struct timeval timeout = { 10, 0 };
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
        char reply[256];
        while (read(fd, reply, sizeof(reply)) > 0) {}
    } else {
        Log([NSString stringWithFormat:@"could not reach RemoteCompanion: %s", strerror(errno)]);
    }
    close(fd);
}

static void Search(NSString *typed) {
    NSString *query = [typed stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!query.length) return;
    NSCharacterSet *plain = [NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"];
    NSString *encoded = [query stringByAddingPercentEncodingWithAllowedCharacters:plain];
    // RemoteCompanion's "url" opens the default browser. It runs in SpringBoard too, so don't block it.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        RCCommand([@"url https://www.google.com/search?q=" stringByAppendingString:encoded]);
    });
}

static UIWindow *promptWindow;
static UIWindow *previousWindow;

static void Close(void) {
    promptWindow.hidden = YES;
    promptWindow = nil;
    [previousWindow makeKeyWindow];
    previousWindow = nil;
}

static void QuickGoogle(void) {
    Log(@"QuickGoogle asked for");
    if (promptWindow) return; // one box at a time

    UIWindowScene *scene = nil;
    for (UIScene *candidate in UIApplication.sharedApplication.connectedScenes) {
        if (![candidate isKindOfClass:UIWindowScene.class]) continue;
        if (!scene || candidate.activationState == UISceneActivationStateForegroundActive) scene = (UIWindowScene *)candidate;
    }
    previousWindow = UIApplication.sharedApplication.keyWindow;
    promptWindow = scene ? [[UIWindow alloc] initWithWindowScene:scene]
                         : [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    promptWindow.frame = UIScreen.mainScreen.bounds;
    promptWindow.windowLevel = UIWindowLevelAlert + 100;
    promptWindow.rootViewController = [UIViewController new];
    [promptWindow makeKeyAndVisible];

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"QuickGoogle" message:nil preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = @"Search Google";
        field.returnKeyType = UIReturnKeySearch;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:^(UIAlertAction *action) {
        Close();
    }]];
    __weak UIAlertController *weakAlert = alert;
    UIAlertAction *search = [UIAlertAction actionWithTitle:@"Search" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *typed = weakAlert.textFields.firstObject.text;
        Close();
        Search(typed);
    }];
    [alert addAction:search];
    alert.preferredAction = search; // the keyboard's Search key presses it
    [promptWindow.rootViewController presentViewController:alert animated:YES completion:^{ Log(@"box shown"); }];
}

#pragma mark - FullShot

// The small note at the bottom of the screen. SpringBoard draws it, so it never shows up in the picture.
static UIWindow *noteWindow;
static int noteNumber;
static void Tapped(void);
static BOOL tapOpensPhotos;

@interface FSTap : NSObject
@end
@implementation FSTap
+ (void)tap { Tapped(); }
@end

static void Note(NSString *text, NSTimeInterval seconds, BOOL tappable, void (^after)(void)) {
    int number = ++noteNumber;
    tapOpensPhotos = NO;
    noteWindow.hidden = YES;
    UIWindowScene *scene = nil;
    for (UIScene *candidate in UIApplication.sharedApplication.connectedScenes) {
        if (![candidate isKindOfClass:UIWindowScene.class]) continue;
        if (!scene || candidate.activationState == UISceneActivationStateForegroundActive) scene = (UIWindowScene *)candidate;
    }
    UILabel *label = [UILabel new];
    label.text = text;
    label.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    label.textColor = UIColor.whiteColor;
    label.textAlignment = NSTextAlignmentCenter;
    label.backgroundColor = [UIColor colorWithWhite:0.1 alpha:0.92];
    label.layer.cornerRadius = 20;
    label.layer.masksToBounds = YES;
    CGSize screen = UIScreen.mainScreen.bounds.size;
    CGFloat width = MIN(screen.width - 40, [label sizeThatFits:screen].width + 40);
    CGRect frame = CGRectMake((screen.width - width) / 2, screen.height - 112, width, 40);
    noteWindow = scene ? [[UIWindow alloc] initWithWindowScene:scene] : [[UIWindow alloc] initWithFrame:frame];
    noteWindow.frame = frame;
    noteWindow.windowLevel = UIWindowLevelAlert + 100;
    noteWindow.userInteractionEnabled = tappable;
    noteWindow.rootViewController = [UIViewController new];
    label.frame = CGRectMake(0, 0, width, 40);
    label.userInteractionEnabled = tappable;
    if (tappable) [label addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:FSTap.class action:@selector(tap)]];
    [noteWindow.rootViewController.view addSubview:label];
    noteWindow.hidden = NO;
    if (seconds <= 0) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (number != noteNumber) return;
        noteWindow.hidden = YES;
        noteWindow = nil;
        if (after) after();
    });
}

static NSString *capturing; // bundle ID being captured
static int captureNumber;
static BOOL captureStarted;

// Each app with FullShot in it leaves its process number here.
static BOOL LoadedIn(NSString *bundle) {
    int token = 0;
    uint64_t pid = 0;
    if (notify_register_check(FSName("loaded", bundle).UTF8String, &token) != NOTIFY_STATUS_OK) return NO;
    notify_get_state(token, &pid);
    notify_cancel(token);
    return pid && (kill((pid_t)pid, 0) == 0 || errno == EPERM);
}

static BOOL askingToStop, stopped;
static CFAbsoluteTime lastTick;

static void Capturing(void) {
    askingToStop = NO;
    Note(@"Capturing\u2026", 0, YES, nil);
}

// First tap asks, second tap stops.
static void Tapped(void) {
    if (tapOpensPhotos) {
        noteNumber++;
        tapOpensPhotos = NO;
        noteWindow.hidden = YES;
        noteWindow = nil;
        [UIApplication.sharedApplication launchApplicationWithIdentifier:@"com.apple.mobileslideshow" suspended:NO];
        return;
    }
    if (!capturing || stopped) return;
    if (!askingToStop) {
        askingToStop = YES;
        Note(@"STOP?! Tap again", 4, YES, ^{ if (capturing && !stopped) Capturing(); });
        return;
    }
    stopped = YES;
    Note(@"Stopping\u2026", 0, NO, nil);
    notify_post(FSName("stop", capturing).UTF8String);
}

static void CaptureEnded(NSString *note) {
    Log([NSString stringWithFormat:@"FullShot: %@ (%@)", note, capturing]);
    capturing = nil;
    Note(note, 2.5, NO, nil);
}

// The app leaves the pictures in its temporary folder; where that is depends on the app.
static NSString *Find(NSString *bundle, int part) {
    NSMutableArray *folders = [FSFolders() mutableCopy];
    LSApplicationProxy *proxy = [NSClassFromString(@"LSApplicationProxy") applicationProxyForIdentifier:bundle];
    NSURL *container = proxy.dataContainerURL;
    if (container.path) [folders addObject:[container.path stringByAppendingPathComponent:@"tmp"]];
    // The newest one, in case an old picture was left behind somewhere.
    NSString *found = nil;
    NSDate *newest = nil;
    for (NSString *folder in folders) {
        NSString *path = [folder stringByAppendingPathComponent:FSFile(bundle, part)];
        NSDate *date = [NSFileManager.defaultManager attributesOfItemAtPath:path error:NULL][NSFileModificationDate];
        if (date && (!newest || [date compare:newest] == NSOrderedDescending)) { found = path; newest = date; }
    }
    if (!found) Log([NSString stringWithFormat:@"no picture %d in %@", part, folders]);
    return found;
}

static void SavePart(NSString *bundle, int part, int parts);

@interface FSSaver : NSObject
@end
@implementation FSSaver
+ (void)image:(UIImage *)image didFinishSavingWithError:(NSError *)error contextInfo:(void *)context {
    NSArray *info = CFBridgingRelease(context);
    [NSFileManager.defaultManager removeItemAtPath:info[0] error:NULL];
    if (error) { CaptureEnded(@"FullShot couldn't save"); return; }
    SavePart(info[1], [info[2] intValue] + 1, [info[3] intValue]);
}
@end

// One at a time, so they arrive in Photos in order.
static void SavePart(NSString *bundle, int part, int parts) {
    if (part > parts) {
        CaptureEnded(parts == 1 ? @"FullShot saved to Photos" : [NSString stringWithFormat:@"FullShot saved %d pictures to Photos", parts]);
        // Stays a little longer, and a tap goes to Photos.
        Note(parts == 1 ? @"FullShot saved to Photos" : [NSString stringWithFormat:@"FullShot saved %d pictures to Photos", parts], 4, YES, nil);
        tapOpensPhotos = YES;
        return;
    }
    NSString *path = Find(bundle, part);
    UIImage *image = path ? [UIImage imageWithContentsOfFile:path] : nil;
    if (!image) { CaptureEnded(@"FullShot couldn't find the picture"); return; }
    UIImageWriteToSavedPhotosAlbum(image, FSSaver.class, @selector(image:didFinishSavingWithError:contextInfo:),
                                   (void *)CFBridgingRetain(@[ path, bundle, @(part), @(parts) ]));
}

static void Done(NSString *bundle) {
    int token = 0;
    uint64_t parts = 0;
    if (notify_register_check(FSName("done", bundle).UTF8String, &token) == NOTIFY_STATUS_OK) {
        notify_get_state(token, &parts);
        notify_cancel(token);
    }
    int count = (int)MIN(parts, 50);
    if (!count) { CaptureEnded(@"FullShot couldn't find the picture"); return; }
    BOOL wasStopped = stopped;
    stopped = YES; // nothing left to stop
    if (!wasStopped) { Note(@"Saving\u2026", 0, NO, nil); SavePart(bundle, 1, count); return; }
    Note(@"FullShot stopped", 1.5, NO, ^{ SavePart(bundle, 1, count); });
}

static void Listen(NSString *name, void (^block)(void)) {
    static NSMutableSet *listening;
    if (!listening) listening = [NSMutableSet set];
    if ([listening containsObject:name]) return;
    [listening addObject:name];
    int token = 0;
    notify_register_dispatch(name.UTF8String, &token, dispatch_get_main_queue(), ^(int ignored) { block(); });
}

// Gives up if the app goes quiet, however long the page is.
static void Watch(int number) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (number != captureNumber || !capturing) return;
        if (CFAbsoluteTimeGetCurrent() - lastTick > 60) CaptureEnded(@"FullShot didn't finish");
        else Watch(number);
    });
}

static void FullShot(void) {
    NSString *bundle = UIApplication.sharedApplication._accessibilityFrontMostApplication.bundleIdentifier;
    if (!bundle) { Note(@"FullShot: open an app first", 2.5, NO, nil); return; }
    if (capturing) return;
    capturing = bundle;
    captureStarted = NO;
    stopped = NO;
    lastTick = CFAbsoluteTimeGetCurrent();
    int number = ++captureNumber;
    Listen(FSName("started", bundle), ^{ captureStarted = YES; });
    Listen(FSName("tick", bundle), ^{ lastTick = CFAbsoluteTimeGetCurrent(); });
    Listen(FSName("done", bundle), ^{ if ([capturing isEqualToString:bundle]) Done(bundle); });
    Listen(FSName("failed", bundle), ^{ if ([capturing isEqualToString:bundle]) CaptureEnded(@"FullShot failed"); });
    Capturing();
    notify_post(FSName("go", bundle).UTF8String);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (number == captureNumber && capturing && !captureStarted)
            CaptureEnded(LoadedIn(capturing) ? @"FullShot is in this app but got no answer" : @"FullShot isn't loaded in this app");
    });
    Watch(number);
}

__attribute__((constructor)) static void Start(void) {
    // 0.4.3 kept the log in a folder of its own; bring it back and drop the empty folder.
    NSString *folder = @"/var/mobile/Documents/RCSidekick";
    [NSFileManager.defaultManager moveItemAtPath:[folder stringByAppendingPathComponent:@"rcsidekick.log"] toPath:FSLogPath error:NULL];
    rmdir(folder.fileSystemRepresentation);
    int token = 0;
    notify_register_dispatch("com.0utlier.rcsidekick/fullshot", &token, dispatch_get_main_queue(), ^(int ignored) {
        FullShot();
    });
    token = 0;
    notify_register_dispatch("com.0utlier.rcsidekick/quickgoogle", &token, dispatch_get_main_queue(), ^(int ignored) {
        QuickGoogle();
    });
    Log(@"loaded");
}
