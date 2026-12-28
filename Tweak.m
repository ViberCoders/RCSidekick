// RCSidekick: extra actions for RemoteCompanion, run inside SpringBoard.
// The add-on file posts a Darwin notification for each action.
#import <UIKit/UIKit.h>
#import <notify.h>
#import <sys/socket.h>
#import <sys/un.h>

// A few lines in a file, so a problem can be tracked down without a computer.
static void Log(NSString *line) {
    NSString *path = @"/var/mobile/Documents/rcsidekick.log";
    NSDictionary *info = [NSFileManager.defaultManager attributesOfItemAtPath:path error:NULL];
    FILE *file = fopen(path.fileSystemRepresentation, info.fileSize > 20000 ? "w" : "a");
    if (!file) return;
    fprintf(file, "%s %s\n", [NSDate date].description.UTF8String, line.UTF8String);
    fclose(file);
}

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

__attribute__((constructor)) static void Start(void) {
    int token = 0;
    notify_register_dispatch("com.0utlier.rcsidekick/quickgoogle", &token, dispatch_get_main_queue(), ^(int ignored) {
        QuickGoogle();
    });
    Log(@"loaded");
}
