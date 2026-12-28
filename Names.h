// Darwin notification names shared by the SpringBoard half and the app half.
// Each carries the app's bundle ID, so only the app on screen wakes up.
#define FSName(kind, bundle) [NSString stringWithFormat:@"com.0utlier.rcsidekick/fullshot." kind ".%@", bundle]
#define FSFile(bundle, part) [NSString stringWithFormat:@"rcsidekick-fullshot-%@-%d.png", bundle, part]

#define FSLogPath @"/var/mobile/Documents/rcsidekick.log"
// Where a picture waits until it is in Photos. Some apps can't use the first choice.
__attribute__((unused)) static NSArray<NSString *> *FSFolders(void) {
    return @[ NSTemporaryDirectory(), @"/var/mobile/tmp", @"/var/tmp", @"/var/mobile/Documents" ];
}

// A few lines in a file, so a problem can be tracked down without a computer.
// Sandboxed apps can't write here, and that is fine.
__attribute__((unused)) static void Log(NSString *line) {
    NSDictionary *info = [NSFileManager.defaultManager attributesOfItemAtPath:FSLogPath error:NULL];
    FILE *file = fopen(FSLogPath.fileSystemRepresentation, [info[NSFileSize] unsignedLongLongValue] > 20000 ? "w" : "a");
    if (!file) return;
    fprintf(file, "%s %s\n", [NSDate date].description.UTF8String, line.UTF8String);
    fclose(file);
}
