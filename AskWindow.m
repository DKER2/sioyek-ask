// The answer window for highlight-and-ask in Sioyek.
//   SioyekAsk <pdf> <page number> <selection position> <selection>
//   SioyekAsk --text <pdf> [first last]   print page text, pages split by \f
#import <Cocoa/Cocoa.h>
#import <CommonCrypto/CommonDigest.h>
#import <PDFKit/PDFKit.h>
#import <WebKit/WebKit.h>
#include <sys/file.h>

static NSString *const kHandoff = @"local.sioyek-ask.handoff";

static int printText(NSArray<NSString *> *args) {
    PDFDocument *doc = [[PDFDocument alloc] initWithURL:[NSURL fileURLWithPath:args[0]]];
    if (!doc) { fprintf(stderr, "The file is missing or isn't a valid PDF.\n"); return 1; }
    if (doc.isLocked) { fprintf(stderr, "It is password-protected.\n"); return 1; }
    NSInteger first = args.count > 2 ? MAX(1, args[1].integerValue) : 1;
    NSInteger last = args.count > 2 ? MIN((NSInteger)doc.pageCount, args[2].integerValue) : (NSInteger)doc.pageCount;
    for (NSInteger i = first; i <= last; i++) @autoreleasepool {
        NSString *text = [[doc pageAtIndex:i - 1].string ?: @"" stringByReplacingOccurrencesOfString:@"\f" withString:@"\n"];
        NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:YES];
        if (i > first) putchar('\f');
        fwrite(data.bytes, 1, data.length, stdout);
    }
    return 0;
}

@interface App : NSObject <NSApplicationDelegate, NSWindowDelegate, WKNavigationDelegate, WKScriptMessageHandler>
@property NSArray<NSString *> *request;  // pdf, page number, selection position, selection
@property NSString *handoffPath;
@property NSString *key;
@property NSString *readmePath;
@property NSPanel *window;
@property WKWebView *web;
@property NSTask *task;
@property BOOL ready;
@end

@implementation App

- (NSString *)resource:(NSString *)name {
    return [NSBundle.mainBundle.executablePath.stringByResolvingSymlinksInPath.stringByDeletingLastPathComponent
            stringByAppendingPathComponent:name];
}

- (void)call:(NSString *)function with:(NSDictionary *)value {
    NSData *json = [NSJSONSerialization dataWithJSONObject:value options:0 error:nil];
    NSString *text = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
    [self.web evaluateJavaScript:[NSString stringWithFormat:@"app.%@(%@)", function, text] completionHandler:nil];
}

// Run ask_core.py, passing each JSON line it prints to `handler` on the main queue.
- (NSTask *)run:(NSArray *)args input:(NSDictionary *)input handler:(void (^)(NSDictionary *))handler {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/python3"];
    task.arguments = [@[[self resource:@"ask_core.py"]] arrayByAddingObjectsFromArray:args];
    NSPipe *output = [NSPipe pipe], *stdinPipe = [NSPipe pipe];
    task.standardOutput = output;
    task.standardInput = stdinPipe;
    NSError *error = nil;
    if (![task launchAndReturnError:&error]) {
        handler(@{@"type": @"error", @"text": error.localizedDescription});
        return nil;
    }
    if (input) [stdinPipe.fileHandleForWriting writeData:[NSJSONSerialization dataWithJSONObject:input options:0 error:nil]];
    [stdinPipe.fileHandleForWriting closeFile];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableData *buffer = [NSMutableData data];
        NSData *newline = [NSData dataWithBytes:"\n" length:1], *chunk;
        __block BOOL finished = NO;
        while ((chunk = output.fileHandleForReading.availableData).length) {
            [buffer appendData:chunk];
            NSRange end;
            while ((end = [buffer rangeOfData:newline options:0 range:NSMakeRange(0, buffer.length)]).location != NSNotFound) {
                id event = [NSJSONSerialization JSONObjectWithData:[buffer subdataWithRange:NSMakeRange(0, end.location)] options:0 error:nil];
                [buffer replaceBytesInRange:NSMakeRange(0, end.location + 1) withBytes:NULL length:0];
                if (![event isKindOfClass:NSDictionary.class]) continue;
                if ([@[@"done", @"error", @"show"] containsObject:event[@"type"]]) finished = YES;
                dispatch_async(dispatch_get_main_queue(), ^{ handler(event); });
            }
        }
        [task waitUntilExit];
        if (!finished) dispatch_async(dispatch_get_main_queue(), ^{
            handler(@{@"type": @"error", @"text": @"The answer stopped before it finished."});
        });
    });
    return task;
}

- (void)showRequest {
    NSArray *r = self.request;
    self.window.title = [[r[0] lastPathComponent] stringByDeletingPathExtension];
    [self run:@[@"show", r[0], r[1], r[2]] input:nil handler:^(NSDictionary *event) {
        if (![event[@"type"] isEqual:@"show"]) { [self call:@"event" with:event]; return; }
        self.readmePath = event[@"path"];
        [self call:@"load" with:@{@"page": event[@"page"], @"readme": event[@"readme"], @"selection": r[3]}];
    }];
    [NSApp activateIgnoringOtherApps:YES];
    [self.window makeKeyAndOrderFront:nil];
    [self.window makeFirstResponder:self.web];
}

- (void)takeHandoff {
    if (!self.ready) return;
    NSArray *next = [NSArray arrayWithContentsOfFile:self.handoffPath];
    [NSFileManager.defaultManager removeItemAtPath:self.handoffPath error:nil];
    if (next.count == 4) self.request = next;
    [self showRequest];
}

- (void)userContentController:(WKUserContentController *)c didReceiveScriptMessage:(WKScriptMessage *)message {
    NSDictionary *m = message.body;
    if (m[@"close"]) [self.window performClose:nil];
    else if (m[@"open"]) {
        if (self.readmePath && [NSFileManager.defaultManager fileExistsAtPath:self.readmePath])
            [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:self.readmePath]];
        else NSBeep();
    } else if (m[@"ask"] && !self.task.isRunning) {
        NSString *pdf = self.request[0];
        self.task = [self run:@[@"ask", pdf, [m[@"page"] stringValue]]
                        input:@{@"question": m[@"ask"], @"selection": m[@"selection"]}
                      handler:^(NSDictionary *event) {
            [self call:@"event" with:event];
            if ([event[@"type"] isEqual:@"done"])
                [self run:@[@"show", pdf, @"0", @""] input:nil handler:^(NSDictionary *shown) {
                    if ([shown[@"type"] isEqual:@"show"]) [self call:@"saved" with:shown];
                }];
        }];
    }
}

- (void)webView:(WKWebView *)w didFinishNavigation:(WKNavigation *)n { self.ready = YES; [self takeHandoff]; }

- (void)webView:(WKWebView *)w decidePolicyForNavigationAction:(WKNavigationAction *)a decisionHandler:(void (^)(WKNavigationActionPolicy))decide {
    decide(a.request.URL.isFileURL && !self.ready ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}

- (void)buildMenu {  // gives the window the usual copy, paste and close shortcuts
    NSMenu *bar = [NSMenu new];
    NSMenuItem *appItem = [bar addItemWithTitle:@"" action:nil keyEquivalent:@""], *editItem = [bar addItemWithTitle:@"" action:nil keyEquivalent:@""];
    appItem.submenu = [NSMenu new];
    [appItem.submenu addItemWithTitle:@"Close" action:@selector(performClose:) keyEquivalent:@"w"];
    [appItem.submenu addItemWithTitle:@"Quit" action:@selector(terminate:) keyEquivalent:@"q"];
    editItem.submenu = [[NSMenu alloc] initWithTitle:@"Edit"];
    [editItem.submenu addItemWithTitle:@"Undo" action:@selector(undo:) keyEquivalent:@"z"];
    [editItem.submenu addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [editItem.submenu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [editItem.submenu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [editItem.submenu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    NSApp.mainMenu = bar;
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    [self buildMenu];
    [NSDistributedNotificationCenter.defaultCenter addObserver:self selector:@selector(takeHandoff) name:kHandoff object:self.key
                                            suspensionBehavior:NSNotificationSuspensionBehaviorDeliverImmediately];
    NSRect screen = NSScreen.mainScreen.visibleFrame;
    CGFloat width = 440, height = MIN(720, screen.size.height - 40);
    self.window = [[NSPanel alloc] initWithContentRect:NSMakeRect(NSMaxX(screen) - width - 20, NSMaxY(screen) - height - 40, width, height)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable
        backing:NSBackingStoreBuffered defer:NO];
    self.window.level = NSFloatingWindowLevel;
    self.window.hidesOnDeactivate = NO;
    self.window.releasedWhenClosed = NO;
    self.window.minSize = NSMakeSize(320, 320);
    self.window.collectionBehavior = NSWindowCollectionBehaviorMoveToActiveSpace | NSWindowCollectionBehaviorFullScreenAuxiliary;
    self.window.delegate = self;
    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
    [config.userContentController addScriptMessageHandler:self name:@"app"];
    self.web = [[WKWebView alloc] initWithFrame:self.window.contentView.bounds configuration:config];
    self.web.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.web.navigationDelegate = self;
    [self.window.contentView addSubview:self.web];
    NSURL *page = [NSURL fileURLWithPath:[self resource:@"window.html"]];
    [self.web loadFileURL:page allowingReadAccessToURL:page];
}

- (void)windowWillClose:(NSNotification *)note { [NSApp terminate:nil]; }
- (void)applicationWillTerminate:(NSNotification *)note { if (self.task.isRunning) [self.task terminate]; }
@end

int main(int argc, const char **argv) {
    @autoreleasepool {
        NSMutableArray<NSString *> *args = [NSMutableArray array];
        for (int i = 1; i < argc; i++) [args addObject:[NSString stringWithUTF8String:argv[i]] ?: @""];
        if (args.count >= 2 && [args[0] isEqual:@"--text"]) return printText([args subarrayWithRange:NSMakeRange(1, args.count - 1)]);
        if (args.count != 4) { fprintf(stderr, "usage: SioyekAsk <pdf> <page> <selection position> <selection>\n"); return 2; }

        const char *path = args[0].stringByResolvingSymlinksInPath.UTF8String;
        unsigned char digest[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256(path, (CC_LONG)strlen(path), digest);
        NSMutableString *key = [NSMutableString string];
        for (int i = 0; i < 12; i++) [key appendFormat:@"%02x", digest[i]];
        NSString *base = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"sioyek-ask-" stringByAppendingString:key]];
        NSString *handoff = [base stringByAppendingString:@".plist"];

        // One window per PDF: if another process holds the lock, pass this request to it.
        int lock = open([base stringByAppendingString:@".lock"].fileSystemRepresentation, O_CREAT | O_RDWR | O_CLOEXEC, 0600);
        if (lock >= 0 && flock(lock, LOCK_EX | LOCK_NB) != 0) {
            [args writeToFile:handoff atomically:YES];
            [NSDistributedNotificationCenter.defaultCenter postNotificationName:kHandoff object:key userInfo:nil deliverImmediately:YES];
            return 0;
        }
        [NSFileManager.defaultManager removeItemAtPath:handoff error:nil];

        App *app = [App new];
        app.request = args;
        app.key = key;
        app.handoffPath = handoff;
        [NSApplication sharedApplication];
        NSApp.activationPolicy = NSApplicationActivationPolicyAccessory;
        NSApp.delegate = app;
        [NSApp run];
    }
    return 0;
}
