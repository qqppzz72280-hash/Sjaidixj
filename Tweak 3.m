// HITVSkip: "تخطي المقدمة" + بطاقة الحلقة التالية
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

@interface NSObject (HVApp)
- (void)seekToTime:(NSTimeInterval)time completionHandler:(void (^)(BOOL))handler;
- (void)nextButtonClickAction:(id)sender;
@end

// قراءة آمنة لخاصية من كائنات التطبيق
static id HVGet(id obj, NSString *key) {
    if (!obj) return nil;
    @try { return [obj valueForKey:key]; } @catch (NSException *e) { return nil; }
}
static NSString *HVStr(id v) { return [v isKindOfClass:[NSString class]] ? v : @""; }
static double HVNum(id v) { return [v respondsToSelector:@selector(doubleValue)] ? [v doubleValue] : 0; }
static NSDictionary *HVDict(id v) { return [v isKindOfClass:[NSDictionary class]] ? v : nil; }
static NSArray *HVArr(id v) { return [v isKindOfClass:[NSArray class]] ? v : nil; }

static void HVJSON(NSString *url, void (^done)(id json)) {
    NSURL *u = [NSURL URLWithString:url];
    if (!u) { done(nil); return; }
    NSURLRequest *req = [NSURLRequest requestWithURL:u cachePolicy:NSURLRequestUseProtocolCachePolicy timeoutInterval:12];
    [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSInteger code = [r isKindOfClass:[NSHTTPURLResponse class]] ? [(NSHTTPURLResponse *)r statusCode] : 0;
        id json = (d && code == 200) ? [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{ done(json); });
    }] resume];
}

// للمقارنة: حروف وأرقام فقط، بدون "Season 2" أو سنة بين قوسين
static NSString *HVClean(NSString *s) {
    NSString *t = [s lowercaseString];
    t = [t stringByReplacingOccurrencesOfString:@"(\\(\\d{4}\\))|(\\b(season|s)\\s*\\d+\\s*$)|(الموسم.*$)"
                                     withString:@"" options:NSRegularExpressionSearch range:NSMakeRange(0, t.length)];
    return [[t componentsSeparatedByCharactersInSet:[[NSCharacterSet alphanumericCharacterSet] invertedSet]]
            componentsJoinedByString:@""];
}

// رقم الموسم مكتوب في آخر اسم المسلسل مثل "بريكن باد2"، وبدون رقم يعني الموسم 1
static NSString *HVBase(NSString *name, NSInteger *season) {
    NSString *t = [name stringByReplacingOccurrencesOfString:@"\\s*\\(\\d+\\)\\s*$" withString:@""
                                                     options:NSRegularExpressionSearch range:NSMakeRange(0, name.length)];
    *season = 1;
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"^(.*\\D)\\s*?(\\d{1,2})\\s*$" options:0 error:NULL];
    NSTextCheckingResult *m = [re firstMatchInString:t options:0 range:NSMakeRange(0, t.length)];
    if (m) {
        NSString *digits = [t substringWithRange:[m rangeAtIndex:2]];
        NSInteger n = 0;
        for (NSUInteger i = 0; i < digits.length; i++) {
            unichar c = [digits characterAtIndex:i];
            if (c >= '0' && c <= '9') n = n * 10 + (c - '0');
            else if (c >= 0x0660 && c <= 0x0669) n = n * 10 + (c - 0x0660);
            else if (c >= 0x06F0 && c <= 0x06F9) n = n * 10 + (c - 0x06F0);
        }
        if (n > 0) *season = n;
        t = [t substringWithRange:[m rangeAtIndex:1]];
    }
    t = [t stringByReplacingOccurrencesOfString:@"\\s*(الموسم|(?i)season)\\s*$" withString:@""
                                        options:NSRegularExpressionSearch range:NSMakeRange(0, t.length)];
    return [t stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
}

static BOOL HVIsArabic(NSString *s) {
    return [s rangeOfString:@"[\\x{0600}-\\x{06FF}]" options:NSRegularExpressionSearch].location != NSNotFound;
}

static NSString *HVNameKey(NSString *base) { return [@"hv.name." stringByAppendingString:base]; }

@interface HVManager : NSObject
@property (nonatomic, weak) UIView *host;
@property (nonatomic, weak) id player;
@property (nonatomic, weak) id control;
@property (nonatomic, copy) NSString *key;
@property (nonatomic, strong) NSDate *changedAt;
@property (nonatomic) double introStart, introEnd, outroStart;
@property (nonatomic, strong) UIButton *skipButton;
@property (nonatomic, strong) UIControl *card;
@property (nonatomic, strong) CAShapeLayer *ring;
@property (nonatomic, strong) NSDate *cardShownAt;
@property (nonatomic) BOOL cardDismissed;
@property (nonatomic, copy) NSString *showName, *nextLine, *posterURL;
@property (nonatomic, strong) UIButton *nameButton;
@property (nonatomic) BOOL needName, exactOutro, askedName;
@end

@implementation HVManager

// البحث عن واجهة المشغّل الظاهرة على الشاشة
- (UIView *)findControlIn:(UIView *)view {
    if (view.hidden) return nil;
    Class cls = NSClassFromString(@"ZFPlayerControlView");
    if (cls && [view isKindOfClass:cls]) return view;
    for (UIView *sub in view.subviews) {
        UIView *found = [self findControlIn:sub];
        if (found) return found;
    }
    return nil;
}

- (void)tick {
    UIView *control = nil;
    for (UIWindow *w in [UIApplication sharedApplication].windows) {
        control = [self findControlIn:w];
        if (control) break;
    }
    id player = HVGet(control, @"player");
    id model = HVGet(player, @"watchingModel");
    id now = HVGet(model, @"nowEpsd");
    NSArray *eps = HVArr(HVGet(model, @"seriesVo"));
    id media = HVGet(player, @"currentPlayerManager");
    UIView *host = control.superview;
    NSUInteger index = (now && eps) ? [eps indexOfObject:now] : NSNotFound;
    if (!host || !media || index == NSNotFound) { [self removeAll]; return; }

    self.control = control;
    self.player = player;
    if (self.host != host) { [self removeViews]; self.host = host; }

    NSString *name = HVStr(HVGet(model, @"filmName"));
    NSInteger season = 1;
    NSString *base = HVBase(name, &season);
    NSInteger episode = (NSInteger)index + 1;
    NSString *key = [NSString stringWithFormat:@"%@|%ld|%ld", name, (long)season, (long)episode];

    if (![key isEqualToString:self.key]) {
        self.key = key;
        self.changedAt = [NSDate date];
        self.introStart = self.introEnd = self.outroStart = -1;
        self.cardDismissed = NO;
        [self removeViews];
        self.needName = NO;
        [self fetch:base season:season episode:episode key:key];
    }

    self.showName = name;
    self.posterURL = HVStr(HVGet(model, @"filmHtUrl"));
    BOOL hasNext = index + 1 < eps.count;
    if (hasNext) {
        NSString *title = HVStr(HVGet(eps[index + 1], @"name"));
        if ([title integerValue] == episode + 1) title = @"";
        self.nextLine = [NSString stringWithFormat:@"S%ld E%ld %@", (long)season, (long)(episode + 1), title];
    }

    double t = HVNum(HVGet(media, @"currentTime"));
    double total = HVNum(HVGet(media, @"totalTime"));
    // ننتظر قليلًا بعد تبديل الحلقة حتى لا نقرأ وقت الحلقة السابقة
    if (total < 60 || [[NSDate date] timeIntervalSinceDate:self.changedAt] < 3 || HVNum(HVGet(player, @"lockedScreen")) != 0) {
        [self removeViews];
        return;
    }

    BOOL inIntro = self.introEnd > 0 && self.introEnd < total && t >= self.introStart && t < self.introEnd - 1;
    if (inIntro) [self showSkip];
    else { [self.skipButton removeFromSuperview]; self.skipButton = nil; }

    // عند بداية أسماء النهاية، وإن لم تكن مسجلة فقبل النهاية بـ 75 ثانية
    self.exactOutro = self.outroStart > total * 0.5 && self.outroStart < total;
    double trigger = self.exactOutro ? self.outroStart : total - 75;
    // زر كتابة الاسم الإنجليزي أول 20 ثانية فقط
    if (self.needName && [[NSDate date] timeIntervalSinceDate:self.changedAt] < 20) [self showNameButton:base];
    else [self removeNameButton];
    if (hasNext && t >= trigger) {
        if (!self.cardDismissed) [self showCard];
    } else {
        self.cardDismissed = NO;
        [self removeCard];
    }
    [self layout];
}

#pragma mark - التوقيت

- (void)fetch:(NSString *)base season:(NSInteger)season episode:(NSInteger)episode key:(NSString *)key {
    NSUserDefaults *store = [NSUserDefaults standardUserDefaults];
    NSString *typed = [store stringForKey:HVNameKey(base)];
    if (!typed.length) typed = [store stringForKey:[@"hv.auto." stringByAppendingString:base]];
    if (typed.length) { [self tryNames:@[typed] at:0 base:base season:season episode:episode key:key]; return; }
    if (!HVIsArabic(base)) { [self tryNames:@[base] at:0 base:base season:season episode:episode key:key]; return; }
    // اسم عربي: نبحث عن مقابله الإنجليزي في ويكيبيديا
    NSString *q = [[base stringByAppendingString:@" مسلسل"] stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet alphanumericCharacterSet]];
    NSString *url = [NSString stringWithFormat:@"https://ar.wikipedia.org/w/api.php?action=query&format=json&generator=search&gsrlimit=6&gsrenablerewrites=1&prop=langlinks&lllang=en&lllimit=50&gsrsearch=%@", q ?: @""];
    __weak HVManager *me = self;
    HVJSON(url, ^(id json) {
        if (![me.key isEqualToString:key]) return;
        NSDictionary *pages = HVDict(HVDict(HVDict(json)[@"query"])[@"pages"]);
        NSArray *sorted = [pages.allValues sortedArrayUsingComparator:^NSComparisonResult(id x, id y) {
            return [@(HVNum(HVDict(x)[@"index"])) compare:@(HVNum(HVDict(y)[@"index"]))];
        }];
        NSMutableArray *names = [NSMutableArray array];
        for (id page in sorted) {
            NSString *title = HVStr(HVDict([HVArr(HVDict(page)[@"langlinks"]) firstObject])[@"*"]);
            title = [title stringByReplacingOccurrencesOfString:@"\\s*\\(.*\\)\\s*$" withString:@""
                                                        options:NSRegularExpressionSearch range:NSMakeRange(0, title.length)];
            if (title.length) [names addObject:title];
        }
        if (!names.count) { me.needName = YES; return; }
        [me tryNames:names at:0 base:base season:season episode:episode key:key];
    });
}

- (void)tryNames:(NSArray *)names at:(NSUInteger)index base:(NSString *)base season:(NSInteger)season episode:(NSInteger)episode key:(NSString *)key {
    if (index >= names.count || index >= 4) {
        self.needName = YES;
        [self report:@"لم أجد المسلسل، تأكد من الاسم"];
        return;
    }
    NSString *wanted = HVClean(names[index]);
    NSString *query = [names[index] stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet alphanumericCharacterSet]];
    __weak HVManager *me = self;
    HVJSON([@"https://api.tvmaze.com/search/shows?q=" stringByAppendingString:query ?: @""], ^(id json) {
        if (![me.key isEqualToString:key]) return;
        if (!json) { [me report:@"تعذر الاتصال بقاعدة التوقيت"]; return; }
        for (id item in HVArr(json)) {
            NSDictionary *show = HVDict(HVDict(item)[@"show"]);
            if (!wanted.length || ![HVClean(HVStr(show[@"name"])) isEqualToString:wanted]) continue;
            NSString *imdb = HVStr(HVDict(show[@"externals"])[@"imdb"]);
            if (!imdb.length) continue;
            [[NSUserDefaults standardUserDefaults] setObject:names[index] forKey:[@"hv.auto." stringByAppendingString:base]];
            [me fetchTimes:imdb season:season episode:episode key:key];
            return;
        }
        [me tryNames:names at:index + 1 base:base season:season episode:episode key:key];
    });
}

- (void)report:(NSString *)text {
    if (!self.askedName || !self.host) return;
    self.askedName = NO;
    CGFloat width = MIN(320, self.host.bounds.size.width - 32);
    UILabel *l = [self label:text frame:CGRectMake((self.host.bounds.size.width - width) / 2, 60, width, 44)
                        font:[UIFont boldSystemFontOfSize:15]];
    l.textAlignment = NSTextAlignmentCenter;
    l.backgroundColor = [UIColor colorWithWhite:0 alpha:0.75];
    l.layer.cornerRadius = 10;
    l.clipsToBounds = YES;
    [self.host addSubview:l];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [l removeFromSuperview]; });
}

#pragma mark - الاسم الإنجليزي (مرة واحدة لكل مسلسل)

- (void)showNameButton:(NSString *)base {
    if (self.nameButton) return;
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    [b setTitle:@"اكتب الاسم بالإنجليزي" forState:UIControlStateNormal];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont boldSystemFontOfSize:14];
    b.backgroundColor = [UIColor colorWithWhite:0.15 alpha:0.85];
    b.layer.cornerRadius = 10;
    b.accessibilityIdentifier = base;
    [b addTarget:self action:@selector(askName:) forControlEvents:UIControlEventTouchUpInside];
    [self.host addSubview:b];
    self.nameButton = b;
}

- (void)askName:(UIButton *)sender {
    NSString *base = sender.accessibilityIdentifier;
    UIViewController *top = self.host.window.rootViewController;
    while (top.presentedViewController) top = top.presentedViewController;
    if (!top || !base.length) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:base
        message:@"اكتب اسم المسلسل بالإنجليزي، مثل: Breaking Bad" preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = [[NSUserDefaults standardUserDefaults] stringForKey:HVNameKey(base)];
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.keyboardType = UIKeyboardTypeASCIICapable;
    }];
    __weak HVManager *me = self;
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:@"حفظ" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *text = [weakAlert.textFields.firstObject.text
                          stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (!text.length) return;
        [[NSUserDefaults standardUserDefaults] setObject:text forKey:HVNameKey(base)];
        me.askedName = YES;
        me.key = nil; // إعادة طلب التوقيت
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"إلغاء" style:UIAlertActionStyleCancel handler:nil]];
    [top presentViewController:alert animated:YES completion:nil];
}

- (void)removeNameButton {
    [self.nameButton removeFromSuperview];
    self.nameButton = nil;
}

- (void)fetchTimes:(NSString *)imdb season:(NSInteger)season episode:(NSInteger)episode key:(NSString *)key {
    NSString *args = [NSString stringWithFormat:@"imdb_id=%@&season=%ld&episode=%ld", imdb, (long)season, (long)episode];
    __weak HVManager *me = self;
    HVJSON([@"https://api.theintrodb.org/v4/media?" stringByAppendingString:args], ^(id json) {
        if (![me.key isEqualToString:key]) return;
        NSDictionary *intro = HVDict([HVArr(HVDict(json)[@"intro"]) firstObject]);
        NSDictionary *credits = HVDict([HVArr(HVDict(json)[@"credits"]) firstObject]);
        if (intro && HVNum(intro[@"end_ms"]) > 0) {
            me.introStart = HVNum(intro[@"start_ms"]) / 1000.0;
            me.introEnd = HVNum(intro[@"end_ms"]) / 1000.0;
        }
        if (credits && HVNum(credits[@"start_ms"]) > 0) me.outroStart = HVNum(credits[@"start_ms"]) / 1000.0;
        if (me.introEnd > 0 && me.outroStart > 0) { [me report:@"تم العثور على التوقيت ✅"]; return; }
        // قاعدة ثانية لما هو ناقص
        HVJSON([@"https://api.introdb.app/segments?" stringByAppendingString:args], ^(id other) {
            if (![me.key isEqualToString:key]) return;
            NSDictionary *i = HVDict(HVDict(other)[@"intro"]);
            NSDictionary *o = HVDict(HVDict(other)[@"outro"]);
            if (me.introEnd <= 0 && i && HVNum(i[@"end_sec"]) > 0) {
                me.introStart = HVNum(i[@"start_sec"]);
                me.introEnd = HVNum(i[@"end_sec"]);
            }
            if (me.outroStart <= 0 && o && HVNum(o[@"start_sec"]) > 0) me.outroStart = HVNum(o[@"start_sec"]);
            [me report:(me.introEnd > 0 || me.outroStart > 0) ? @"تم العثور على التوقيت ✅" : @"لا يوجد توقيت مسجل لهذه الحلقة"];
        });
    });
}

#pragma mark - الأزرار

- (void)showSkip {
    if (self.skipButton) return;
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    [b setTitle:@"تخطي المقدمة" forState:UIControlStateNormal];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont boldSystemFontOfSize:16];
    b.backgroundColor = [UIColor colorWithWhite:0.15 alpha:0.85];
    b.layer.cornerRadius = 10;
    [b addTarget:self action:@selector(skipTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.host addSubview:b];
    self.skipButton = b;
}

- (void)skipTapped {
    id media = HVGet(self.player, @"currentPlayerManager");
    if (self.introEnd > 0 && [media respondsToSelector:@selector(seekToTime:completionHandler:)]) {
        [(NSObject *)media seekToTime:self.introEnd completionHandler:^(BOOL finished) {}];
    }
    [self.skipButton removeFromSuperview];
    self.skipButton = nil;
}

- (UILabel *)label:(NSString *)text frame:(CGRect)frame font:(UIFont *)font {
    UILabel *l = [[UILabel alloc] initWithFrame:frame];
    l.text = text;
    l.font = font;
    l.textColor = [UIColor whiteColor];
    l.textAlignment = NSTextAlignmentRight;
    l.numberOfLines = 2;
    return l;
}

- (void)showCard {
    if (!self.card) {
        UIControl *card = [[UIControl alloc] initWithFrame:CGRectMake(0, 0, 370, 100)];
        card.backgroundColor = [UIColor colorWithRed:0.20 green:0.21 blue:0.23 alpha:0.96];
        card.layer.cornerRadius = 16;
        [card addTarget:self action:@selector(nextTapped) forControlEvents:UIControlEventTouchUpInside];

        UIImageView *image = [[UIImageView alloc] initWithFrame:CGRectMake(226, 12, 132, 76)];
        image.contentMode = UIViewContentModeScaleAspectFill;
        image.clipsToBounds = YES;
        image.layer.cornerRadius = 10;
        image.backgroundColor = [UIColor darkGrayColor];
        [card addSubview:image];
        NSURL *url = [NSURL URLWithString:self.posterURL ?: @""];
        if (url.scheme) {
            [[[NSURLSession sharedSession] dataTaskWithURL:url completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
                UIImage *img = d ? [UIImage imageWithData:d] : nil;
                dispatch_async(dispatch_get_main_queue(), ^{ image.image = img; });
            }] resume];
        }

        [card addSubview:[self label:self.showName frame:CGRectMake(70, 12, 144, 24) font:[UIFont boldSystemFontOfSize:17]]];
        [card addSubview:[self label:self.nextLine frame:CGRectMake(70, 40, 144, 46) font:[UIFont systemFontOfSize:15]]];

        UIBezierPath *circle = [UIBezierPath bezierPathWithArcCenter:CGPointMake(36, 50) radius:19
                                                          startAngle:-M_PI_2 endAngle:3 * M_PI_2 clockwise:YES];
        CAShapeLayer *track = [CAShapeLayer layer];
        track.path = circle.CGPath;
        track.fillColor = [UIColor clearColor].CGColor;
        track.strokeColor = [UIColor colorWithWhite:1 alpha:0.3].CGColor;
        track.lineWidth = 3;
        [card.layer addSublayer:track];
        CAShapeLayer *ring = [CAShapeLayer layer];
        ring.path = circle.CGPath;
        ring.fillColor = [UIColor clearColor].CGColor;
        ring.strokeColor = [UIColor systemBlueColor].CGColor;
        ring.lineWidth = 3;
        ring.strokeEnd = 0;
        [card.layer addSublayer:ring];
        UILabel *play = [self label:@"\u25B6\uFE0E" frame:CGRectMake(21, 37, 32, 26) font:[UIFont systemFontOfSize:17]];
        play.textAlignment = NSTextAlignmentCenter;
        [card addSubview:play];

        // زر إغلاق لمن يريد متابعة الأسماء
        UIButton *close = [UIButton buttonWithType:UIButtonTypeCustom];
        close.frame = CGRectMake(0, 0, 30, 30);
        [close setTitle:@"✕" forState:UIControlStateNormal];
        [close addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];
        [card addSubview:close];

        for (UIView *v in card.subviews) {
            if (v != close) v.userInteractionEnabled = NO;
        }
        [self.host addSubview:card];
        self.card = card;
        self.ring = ring;
        ring.hidden = !self.exactOutro;
        self.cardShownAt = [NSDate date];
    }
    // بدون توقيت دقيق لا ننتقل تلقائيًا حتى لا نقطع أحداث الحلقة
    self.ring.hidden = !self.exactOutro;
    if (!self.exactOutro) { self.cardShownAt = [NSDate date]; return; }
    // عدّ تنازلي 10 ثوانٍ ثم تشغيل الحلقة التالية، ويتوقف عند الإيقاف المؤقت
    id media = HVGet(self.player, @"currentPlayerManager");
    if (HVNum(HVGet(media, @"isPlaying")) == 0) {
        self.cardShownAt = [NSDate dateWithTimeIntervalSinceNow:-10 * self.ring.strokeEnd];
        return;
    }
    double part = [[NSDate date] timeIntervalSinceDate:self.cardShownAt] / 10.0;
    self.ring.strokeEnd = MIN(part, 1.0);
    if (part >= 1.0) [self nextTapped];
}

- (void)closeTapped {
    self.cardDismissed = YES;
    [self removeCard];
}

- (void)nextTapped {
    self.cardDismissed = YES;
    [self removeCard];
    id land = HVGet(self.control, @"landScapeControlView");
    // نفس دالة زر "الحلقة التالية" في التطبيق
    if ([land respondsToSelector:@selector(nextButtonClickAction:)]) {
        [land nextButtonClickAction:HVGet(land, @"nextEpBtn")];
    }
}

- (void)layout {
    CGSize size = self.host.bounds.size;
    UIEdgeInsets safe = self.host.safeAreaInsets;
    CGFloat right = size.width - MAX(safe.right, 24);
    CGFloat bottom = size.height - MAX(safe.bottom, 16) - 48;
    if (self.card) {
        CGFloat scale = MIN(1.0, (size.width - 48) / 370.0);
        self.card.transform = CGAffineTransformMakeScale(scale, scale);
        self.card.center = CGPointMake(right - 185 * scale, bottom - 50 * scale);
        [self.host bringSubviewToFront:self.card];
    }
    if (self.skipButton) {
        CGFloat y = self.card ? CGRectGetMinY(self.card.frame) - 54 : bottom - 44;
        self.skipButton.frame = CGRectMake(right - 140, y, 140, 44);
        [self.host bringSubviewToFront:self.skipButton];
    }
    if (self.nameButton) {
        self.nameButton.frame = CGRectMake(MAX(safe.left, 24), bottom - 40, 190, 40);
        [self.host bringSubviewToFront:self.nameButton];
    }
}

- (void)removeCard {
    [self.card removeFromSuperview];
    self.card = nil;
    self.ring = nil;
}

- (void)removeViews {
    [self removeNameButton];
    [self.skipButton removeFromSuperview];
    self.skipButton = nil;
    [self removeCard];
}

- (void)removeAll {
    [self removeViews];
    self.key = nil;
}

@end

#pragma mark - صفحتي (تصميم رقم 3)

@interface NSObject (HVProfileApp)
- (void)handelUniversalActionWith:(NSInteger)index;
- (void)toHistory;
- (void)collectionView:(UICollectionView *)view didSelectItemAtIndexPath:(NSIndexPath *)path;
@end

static NSString *HVAvatarPath(void) {
    NSString *dir = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return [dir stringByAppendingPathComponent:@"velix_avatar.jpg"];
}

static UIColor *HVAccent(void) { return [UIColor colorWithRed:0.55 green:0.28 blue:0.53 alpha:1]; }

static UIView *HVFind(UIView *view, BOOL (^match)(UIView *)) {
    if (view.hidden) return nil;
    if (match(view)) return view;
    for (UIView *sub in view.subviews) {
        UIView *found = HVFind(sub, match);
        if (found) return found;
    }
    return nil;
}

@interface HVProfile : NSObject <UIImagePickerControllerDelegate, UINavigationControllerDelegate>
@property (nonatomic, weak) UIViewController *page;
@property (nonatomic, weak) UIView *historyCell;
@property (nonatomic, strong) UIScrollView *screen;
@property (nonatomic, copy) NSString *signature;
@property (nonatomic, strong) NSArray<NSIndexPath *> *paths;
@end

@implementation HVProfile

- (void)tick {
    Class cls = NSClassFromString(@"KTUniversalViewController");
    if (!cls) return;
    UIView *root = nil;
    for (UIWindow *w in [UIApplication sharedApplication].windows) {
        root = HVFind(w, ^BOOL(UIView *v) { return [v.nextResponder isKindOfClass:cls]; });
        if (root) break;
    }
    if (!root) return;
    UIViewController *page = (UIViewController *)root.nextResponder;
    UIView *table = HVGet(page, @"tableView");
    UIView *header = HVGet(page, @"universalView");
    NSString *uid = HVStr(HVGet(HVGet(header, @"uidLabel"), @"text"));
    if (!table || !uid.length) return;
    self.page = page;

    // سجل المشاهدة من خلايا التطبيق نفسه
    Class cellClass = NSClassFromString(@"KTUniversalHistoryCell");
    UIView *cell = cellClass ? HVFind(table, ^BOOL(UIView *v) { return [v isKindOfClass:cellClass]; }) : nil;
    self.historyCell = cell;
    UICollectionView *list = HVGet(cell, @"collectionView");
    NSArray<NSIndexPath *> *paths = [[list indexPathsForVisibleItems] sortedArrayUsingSelector:@selector(compare:)];
    if (paths.count > 2) paths = [paths subarrayWithRange:NSMakeRange(0, 2)];
    NSMutableArray *items = [NSMutableArray array];
    NSMutableString *sig = [NSMutableString stringWithFormat:@"%@|%.0f|%.0f", uid, root.bounds.size.width, root.bounds.size.height];
    UIImage *appAvatar = HVGet(HVGet(header, @"avatarView"), @"image");
    [sig appendFormat:@"|%@|%@|%p", [[NSUserDefaults standardUserDefaults] stringForKey:@"velix.name"],
     HVGet(HVGet(header, @"nameLabel"), @"text"), appAvatar];
    for (NSIndexPath *path in paths) {
        UICollectionViewCell *item = [list cellForItemAtIndexPath:path];
        UIImageView *picture = HVGet(item, @"imageView");
        UIImage *image = picture.image;
        NSString *title = HVStr(HVGet(HVGet(item, @"textLabel"), @"text"));
        NSString *time = HVStr(HVGet(HVGet(item, @"timeLabel"), @"text"));
        [items addObject:@{ @"title": title, @"time": time, @"image": image ?: [UIImage new] }];
        [sig appendFormat:@"|%@|%@|%p", title, time, image];
    }
    self.paths = paths;

    // إخفاء الترتيب القديم (يبقى موجودًا حتى تعمل أزراره)
    table.alpha = 0;
    header.alpha = 0;
    if (![sig isEqualToString:self.signature] || self.screen.superview != root) {
        self.signature = sig;
        [self build:root uid:uid items:items];
    }
    [root bringSubviewToFront:self.screen];
}

- (UILabel *)text:(NSString *)text frame:(CGRect)frame size:(CGFloat)size bold:(BOOL)bold in:(UIView *)parent {
    UILabel *l = [[UILabel alloc] initWithFrame:frame];
    l.text = text;
    l.font = bold ? [UIFont boldSystemFontOfSize:size] : [UIFont systemFontOfSize:size];
    l.textColor = [UIColor whiteColor];
    l.textAlignment = NSTextAlignmentCenter;
    [parent addSubview:l];
    return l;
}

- (UIButton *)button:(CGRect)frame tag:(NSInteger)tag action:(SEL)action in:(UIView *)parent {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = frame;
    b.tag = tag;
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [parent addSubview:b];
    return b;
}

- (UIImageView *)picture:(UIImage *)image frame:(CGRect)frame radius:(CGFloat)radius in:(UIView *)parent {
    UIImageView *v = [[UIImageView alloc] initWithFrame:frame];
    v.image = image;
    v.contentMode = UIViewContentModeScaleAspectFill;
    v.clipsToBounds = YES;
    v.layer.cornerRadius = radius;
    v.backgroundColor = [UIColor colorWithWhite:1 alpha:0.08];
    [parent addSubview:v];
    return v;
}

- (void)build:(UIView *)root uid:(NSString *)uid items:(NSArray *)items {
    CGPoint offset = self.screen.contentOffset;
    [self.screen removeFromSuperview];
    CGFloat width = root.bounds.size.width;
    UIScrollView *screen = [[UIScrollView alloc] initWithFrame:root.bounds];
    screen.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    screen.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    screen.showsVerticalScrollIndicator = NO;
    UIColor *glass = [UIColor colorWithWhite:1 alpha:0.09];
    UIColor *grey = [UIColor colorWithWhite:1 alpha:0.65];

    // الغلاف المغبش من آخر مشاهدة
    UIImage *first = items.firstObject[@"image"];
    UIImageView *cover = [self picture:first frame:CGRectMake(0, 0, width, 240) radius:0 in:screen];
    cover.backgroundColor = [UIColor clearColor];
    UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleDark]];
    blur.frame = cover.bounds;
    blur.alpha = 0.85;
    [cover addSubview:blur];
    CAGradientLayer *fade = [CAGradientLayer layer];
    fade.frame = cover.bounds;
    fade.colors = @[(id)[UIColor blackColor].CGColor, (id)[UIColor clearColor].CGColor];
    fade.locations = @[@0.35, @1.0];
    cover.layer.mask = fade;

    UIView *header = HVGet(self.page, @"universalView");
    UIImage *mine = [UIImage imageWithContentsOfFile:HVAvatarPath()] ?: HVGet(HVGet(header, @"avatarView"), @"image");
    NSString *myName = [[NSUserDefaults standardUserDefaults] stringForKey:@"velix.name"];
    if (!myName.length) myName = HVStr(HVGet(HVGet(header, @"nameLabel"), @"text"));
    UIImageView *avatar = [self picture:mine frame:CGRectMake(width / 2 - 52, 92, 104, 104) radius:52 in:screen];
    avatar.layer.borderWidth = 3;
    avatar.layer.borderColor = HVAccent().CGColor;
    [self text:myName frame:CGRectMake(16, 206, width - 32, 32) size:23 bold:YES in:screen];
    [self button:CGRectMake(width / 2 - 52, 92, 104, 104) tag:0 action:@selector(changePhoto) in:screen];
    [self button:CGRectMake(40, 204, width - 80, 34) tag:0 action:@selector(changeName) in:screen];
    UIButton *copy = [self button:CGRectMake(width / 2 - 110, 240, 220, 28) tag:0 action:@selector(copyID:) in:screen];
    [copy setTitle:[NSString stringWithFormat:@"%@  •  Copy", uid] forState:UIControlStateNormal];
    [copy setTitleColor:grey forState:UIControlStateNormal];
    copy.titleLabel.font = [UIFont systemFontOfSize:13];
    copy.accessibilityIdentifier = uid;

    // الأزرار الدائرية بنفس ترتيب التطبيق
    NSArray *titles = @[@"Favorites", @"Downloads", @"Share", @"Setting", @"Feedback"];
    NSArray *icons = @[@"star", @"arrow.down.circle", @"square.and.arrow.up", @"gearshape", @"square.and.pencil"];
    CGFloat step = (width - 16) / 5, size = MIN(58, step - 10);
    for (NSInteger i = 0; i < 5; i++) {
        CGFloat x = 8 + step * i;
        UIButton *b = [self button:CGRectMake(x + (step - size) / 2, 290, size, size) tag:i action:@selector(action:) in:screen];
        b.backgroundColor = glass;
        b.layer.cornerRadius = size / 2;
        b.layer.borderWidth = 1;
        b.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.18].CGColor;
        [b setImage:[UIImage systemImageNamed:icons[i]] forState:UIControlStateNormal];
        b.tintColor = [UIColor whiteColor];
        b.accessibilityLabel = titles[i];
        [self text:titles[i] frame:CGRectMake(x, 296 + size, step, 18) size:12 bold:YES in:screen];
    }

    [self text:@"View history" frame:CGRectMake(20, 400, 200, 26) size:19 bold:YES in:screen].textAlignment = NSTextAlignmentLeft;
    UIButton *more = [self button:CGRectMake(width - 100, 398, 80, 30) tag:0 action:@selector(more) in:screen];
    [more setTitle:@"More ›" forState:UIControlStateNormal];
    [more setTitleColor:grey forState:UIControlStateNormal];
    more.titleLabel.font = [UIFont systemFontOfSize:14];

    CGFloat tile = (width - 52) / 2;
    for (NSUInteger i = 0; i < items.count && i < 2; i++) {
        CGFloat x = 20 + (tile + 12) * i;
        [self picture:items[i][@"image"] frame:CGRectMake(x, 436, tile, 104) radius:12 in:screen];
        [self button:CGRectMake(x, 436, tile, 130) tag:i action:@selector(open:) in:screen];
        [self text:items[i][@"title"] frame:CGRectMake(x, 546, tile, 20) size:13 bold:NO in:screen];
    }

    if (items.count) {
        UIButton *card = [self button:CGRectMake(16, 584, width - 32, 84) tag:0 action:@selector(open:) in:screen];
        card.backgroundColor = glass;
        card.layer.cornerRadius = 18;
        [self text:@"Continue watching" frame:CGRectMake(34, 602, width - 140, 24) size:17 bold:YES in:screen].textAlignment = NSTextAlignmentLeft;
        NSString *line = [NSString stringWithFormat:@"%@  •  %@", items[0][@"title"], items[0][@"time"]];
        UILabel *info = [self text:line frame:CGRectMake(34, 630, width - 140, 20) size:13 bold:NO in:screen];
        info.textAlignment = NSTextAlignmentLeft;
        info.textColor = grey;
        UILabel *play = [self text:@"\u25B6\uFE0E" frame:CGRectMake(width - 84, 603, 46, 46) size:18 bold:NO in:screen];
        play.backgroundColor = HVAccent();
        play.layer.cornerRadius = 23;
        play.clipsToBounds = YES;
    }
    screen.contentSize = CGSizeMake(width, 790);
    screen.contentOffset = offset;
    [root addSubview:screen];
    self.screen = screen;
}

- (void)changePhoto {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"الصورة" message:nil preferredStyle:UIAlertControllerStyleAlert];
    __weak HVProfile *me = self;
    [sheet addAction:[UIAlertAction actionWithTitle:@"اختيار من الصور" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        UIImagePickerController *picker = [UIImagePickerController new];
        picker.sourceType = UIImagePickerControllerSourceTypePhotoLibrary;
        picker.allowsEditing = YES;
        picker.delegate = me;
        [me.page presentViewController:picker animated:YES completion:nil];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"الصورة الافتراضية" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [[NSFileManager defaultManager] removeItemAtPath:HVAvatarPath() error:NULL];
        me.signature = nil;
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"إلغاء" style:UIAlertActionStyleCancel handler:nil]];
    [self.page presentViewController:sheet animated:YES completion:nil];
}

- (void)imagePickerController:(UIImagePickerController *)picker didFinishPickingMediaWithInfo:(NSDictionary<UIImagePickerControllerInfoKey, id> *)info {
    UIImage *image = info[UIImagePickerControllerEditedImage] ?: info[UIImagePickerControllerOriginalImage];
    if (image) [UIImageJPEGRepresentation(image, 0.85) writeToFile:HVAvatarPath() atomically:YES];
    self.signature = nil;
    [picker dismissViewControllerAnimated:YES completion:nil];
}

- (void)imagePickerControllerDidCancel:(UIImagePickerController *)picker {
    [picker dismissViewControllerAnimated:YES completion:nil];
}

- (void)changeName {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"الاسم" message:@"اتركه فارغًا للاسم الافتراضي" preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *f) { f.text = [[NSUserDefaults standardUserDefaults] stringForKey:@"velix.name"]; }];
    __weak UIAlertController *weakAlert = alert;
    __weak HVProfile *me = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"حفظ" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [[NSUserDefaults standardUserDefaults] setObject:weakAlert.textFields.firstObject.text ?: @"" forKey:@"velix.name"];
        me.signature = nil;
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"إلغاء" style:UIAlertActionStyleCancel handler:nil]];
    [self.page presentViewController:alert animated:YES completion:nil];
}

- (void)action:(UIButton *)sender {
    if ([self.page respondsToSelector:@selector(handelUniversalActionWith:)])
        [(NSObject *)self.page handelUniversalActionWith:sender.tag];
}

- (void)more {
    if ([self.page respondsToSelector:@selector(toHistory)]) [(NSObject *)self.page toHistory];
}

- (void)open:(UIButton *)sender {
    UICollectionView *list = HVGet(self.historyCell, @"collectionView");
    if (list && (NSUInteger)sender.tag < self.paths.count &&
        [self.historyCell respondsToSelector:@selector(collectionView:didSelectItemAtIndexPath:)])
        [(NSObject *)self.historyCell collectionView:list didSelectItemAtIndexPath:self.paths[sender.tag]];
}

- (void)copyID:(UIButton *)sender {
    [UIPasteboard generalPasteboard].string = sender.accessibilityIdentifier;
    [sender setTitle:@"Copied ✓" forState:UIControlStateNormal];
}

@end

static HVProfile *gProfile;
static HVManager *gManager;

#pragma mark - VELIX: العلامة

static UIImage *HVMark(void) {
    static UIImage *mark;
    if (!mark) mark = [UIImage imageWithContentsOfFile:[[NSBundle mainBundle] pathForResource:@"velix_word" ofType:@"png"]];
    return mark;
}

static void HVWalk(UIView *view, void (^visit)(UIView *)) {
    if (view.hidden || view.alpha < 0.05) return;
    visit(view);
    for (UIView *sub in [view.subviews copy]) HVWalk(sub, visit);
}

static UIViewController *HVController(UIView *view) {
    UIResponder *r = view;
    while (r && ![r isKindOfClass:[UIViewController class]]) r = r.nextResponder;
    return (UIViewController *)r;
}

// علامة صغيرة أسفل يسار كل بوستر
static void HVStamp(UIImageView *poster) {
    CGFloat w = poster.bounds.size.width, h = poster.bounds.size.height;
    UIView *old = [poster viewWithTag:7701];
    BOOL shape = w >= 70 && h >= 60 && w <= 430 && (h >= w * 1.2 || w >= h * 1.35);
    BOOL inCell = NO;
    for (UIView *v = poster.superview; v; v = v.superview)
        if ([v isKindOfClass:[UICollectionViewCell class]] || [v isKindOfClass:[UITableViewCell class]]) { inCell = YES; break; }
    if (!shape || !inCell || !poster.image) { [old removeFromSuperview]; return; }
    CGFloat width = MIN(56, MAX(30, w * 0.34)), height = width / 3.6;
    if (!old) {
        UIImageView *m = [[UIImageView alloc] initWithImage:HVMark()];
        m.tag = 7701;
        m.contentMode = UIViewContentModeScaleAspectFit;
        m.layer.shadowColor = [UIColor blackColor].CGColor;
        m.layer.shadowOpacity = 0.9;
        m.layer.shadowRadius = 3;
        m.layer.shadowOffset = CGSizeZero;
        [poster addSubview:m];
        old = m;
    }
    old.frame = CGRectMake(5, h - height - 5, width, height);
}

#pragma mark - VELIX: المشغّل

@interface HVPlayerUI : NSObject
@property (nonatomic, weak) UIView *host;
@property (nonatomic, strong) UIView *edges, *panel;
@property (nonatomic, strong) UIButton *light, *sound;
@property (nonatomic, strong) UIImageView *mark;
@property (nonatomic, strong) NSDate *touched;
@property (nonatomic) NSInteger mode;
@end

@implementation HVPlayerUI

- (void)remove {
    [self.edges removeFromSuperview]; [self.light removeFromSuperview];
    [self.sound removeFromSuperview]; [self.mark removeFromSuperview];
    [self closePanel];
    self.edges = nil; self.light = nil; self.sound = nil; self.mark = nil;
}

- (void)closePanel {
    [self.panel removeFromSuperview];
    self.panel = nil;
    self.mode = 0;
}

- (UIButton *)round:(NSString *)symbol action:(SEL)action {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = CGRectMake(0, 0, 44, 44);
    b.backgroundColor = [UIColor colorWithWhite:0 alpha:0.5];
    b.layer.cornerRadius = 22;
    b.layer.borderWidth = 1;
    b.layer.borderColor = [UIColor colorWithRed:0.66 green:0.3 blue:0.95 alpha:0.8].CGColor;
    b.tintColor = [UIColor whiteColor];
    [b setImage:[UIImage systemImageNamed:symbol] forState:UIControlStateNormal];
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}

// إطار بنفسجي رفيع من الجهات الأربع
- (UIView *)frameViewFor:(CGSize)size {
    UIView *v = [[UIView alloc] initWithFrame:CGRectMake(0, 0, size.width, size.height)];
    v.userInteractionEnabled = NO;
    UIColor *purple = [UIColor colorWithRed:0.45 green:0.12 blue:0.78 alpha:0.95];
    CGFloat t = 14;
    CGRect rects[4] = { CGRectMake(0, 0, size.width, t), CGRectMake(0, size.height - t, size.width, t),
                        CGRectMake(0, 0, t, size.height), CGRectMake(size.width - t, 0, t, size.height) };
    CGPoint starts[4] = { CGPointMake(0.5, 0), CGPointMake(0.5, 1), CGPointMake(0, 0.5), CGPointMake(1, 0.5) };
    CGPoint ends[4] = { CGPointMake(0.5, 1), CGPointMake(0.5, 0), CGPointMake(1, 0.5), CGPointMake(0, 0.5) };
    for (NSInteger i = 0; i < 4; i++) {
        CAGradientLayer *g = [CAGradientLayer layer];
        g.frame = rects[i];
        g.colors = @[(id)purple.CGColor, (id)[purple colorWithAlphaComponent:0].CGColor];
        g.startPoint = starts[i];
        g.endPoint = ends[i];
        [v.layer addSublayer:g];
    }
    return v;
}

- (void)tick:(UIView *)control {
    UIView *host = control.superview;
    if (!host || host.bounds.size.width < host.bounds.size.height) { [self remove]; return; }
    if (self.host != host) { [self remove]; self.host = host; }

    // إخفاء التدرج البنفسجي العريض القديم خلف الفيديو
    UIViewController *page = HVController(control);
    Class old = NSClassFromString(@"HSGradientView");
    if (page && old) {
        page.view.backgroundColor = [UIColor blackColor];
        for (UIView *sub in page.view.subviews) if ([sub isKindOfClass:old]) sub.hidden = YES;
    }

    CGSize size = host.bounds.size;
    if (!self.edges || !CGSizeEqualToSize(self.edges.bounds.size, size)) {
        [self.edges removeFromSuperview];
        self.edges = [self frameViewFor:size];
        [host addSubview:self.edges];
        [host sendSubviewToBack:self.edges];
        [host insertSubview:self.edges belowSubview:control];
    }
    if (!self.mark) {
        self.mark = [[UIImageView alloc] initWithImage:HVMark()];
        self.mark.contentMode = UIViewContentModeScaleAspectFit;
        self.mark.alpha = 0.75;
        [host addSubview:self.mark];
    }
    self.mark.frame = CGRectMake(MAX(host.safeAreaInsets.left, 20), size.height - 44, 78, 22);

    if (!self.light) {
        self.light = [self round:@"sun.max.fill" action:@selector(showLight)];
        self.sound = [self round:@"speaker.wave.2.fill" action:@selector(showSound)];
        [host addSubview:self.light];
        [host addSubview:self.sound];
    }
    CGFloat x = size.width - MAX(host.safeAreaInsets.right, 20) - 44;
    self.light.frame = CGRectMake(x, size.height / 2 - 52, 44, 44);
    self.sound.frame = CGRectMake(x, size.height / 2 + 4, 44, 44);

    // الأزرار تظهر وتختفي مع أزرار المشغّل
    id land = HVGet(control, @"landScapeControlView");
    UIView *tool = HVGet(land, @"topToolView");
    BOOL show = !tool || (!tool.hidden && tool.alpha > 0.1 && ![(UIView *)land isHidden]);
    if (HVNum(HVGet(HVGet(control, @"player"), @"lockedScreen")) != 0) { show = NO; [self closePanel]; }
    if (self.panel && [[NSDate date] timeIntervalSinceDate:self.touched] > 4) [self closePanel];
    self.light.hidden = self.sound.hidden = !(show || self.panel);
    [host bringSubviewToFront:self.light];
    [host bringSubviewToFront:self.sound];
    if (self.panel) [host bringSubviewToFront:self.panel];
}

- (void)openPanel:(NSInteger)mode {
    if (self.mode == mode) { [self closePanel]; return; }
    [self closePanel];
    UIView *host = self.host;
    if (!host) return;
    self.mode = mode;
    self.touched = [NSDate date];
    UIView *panel = [[UIView alloc] initWithFrame:CGRectMake(CGRectGetMinX(self.light.frame) - 252,
                    mode == 1 ? CGRectGetMinY(self.light.frame) : CGRectGetMinY(self.sound.frame), 240, 44)];
    panel.backgroundColor = [UIColor colorWithWhite:0 alpha:0.7];
    panel.layer.cornerRadius = 22;
    // يمنع سحب المشغّل من خطف سحب المؤشر
    UIPanGestureRecognizer *guard = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(keep)];
    guard.cancelsTouchesInView = NO;
    [panel addGestureRecognizer:guard];
    if (mode == 1) {
        UISlider *s = [[UISlider alloc] initWithFrame:CGRectMake(16, 7, 208, 30)];
        s.value = [UIScreen mainScreen].brightness;
        s.minimumTrackTintColor = [UIColor colorWithRed:0.66 green:0.3 blue:0.95 alpha:1];
        [s addTarget:self action:@selector(lightChanged:) forControlEvents:UIControlEventValueChanged];
        [panel addSubview:s];
    } else {
        Class volume = NSClassFromString(@"MPVolumeView");
        UIView *v = [[volume alloc] initWithFrame:CGRectMake(16, 12, 208, 24)];
        v.tintColor = [UIColor colorWithRed:0.66 green:0.3 blue:0.95 alpha:1];
        if (v) [panel addSubview:v];
    }
    [host addSubview:panel];
    self.panel = panel;
}

- (void)showLight { [self openPanel:1]; }
- (void)showSound { [self openPanel:2]; }
- (void)keep { self.touched = [NSDate date]; }
- (void)lightChanged:(UISlider *)s { [UIScreen mainScreen].brightness = s.value; self.touched = [NSDate date]; }

@end

#pragma mark - VELIX: الرئيسية

@interface HVHome : NSObject
@property (nonatomic, weak) UIViewController *page;
@property (nonatomic, weak) UIScrollView *scroll;
@property (nonatomic, strong) UIView *top;
@property (nonatomic, strong) NSArray *items;
@property (nonatomic, copy) NSString *signature;
@end

@implementation HVHome

- (void)header:(UIView *)window {
    __block UILabel *title = nil;
    HVWalk(window, ^(UIView *v) {
        if ([v isKindOfClass:[UILabel class]] && [((UILabel *)v).text isEqualToString:@"Tonight for you"]) title = (UILabel *)v;
    });
    UIView *bar = title.superview;
    if (!bar) return;
    title.alpha = 0;
    CGFloat mid = CGRectGetMidY(title.frame);
    for (UIView *sub in bar.subviews) {
        if ([sub isKindOfClass:[UIImageView class]] && sub.tag != 7702 && sub.bounds.size.width <= 64 && CGRectGetMinX(sub.frame) < 40) sub.alpha = 0;
    }
    UIImageView *word = (UIImageView *)[bar viewWithTag:7702];
    if (!word) {
        word = [[UIImageView alloc] initWithImage:HVMark()];
        word.tag = 7702;
        word.contentMode = UIViewContentModeScaleAspectFit;
        [bar addSubview:word];
    }
    word.frame = CGRectMake(16, mid - 20, 140, 40);
}

- (NSArray *)history {
    Class tool = NSClassFromString(@"KTHistoryTool");
    if (![tool respondsToSelector:NSSelectorFromString(@"sharedInstance")]) return @[];
    id shared = [tool valueForKey:@"sharedInstance"];
    NSArray *all = HVArr(HVGet(shared, @"getAllWatchHistoryData"));
    all = [all sortedArrayUsingComparator:^NSComparisonResult(id a, id b) {
        double x = HVNum(HVGet(a, @"timestamp")), y = HVNum(HVGet(b, @"timestamp"));
        return x < y ? NSOrderedDescending : (x > y ? NSOrderedAscending : NSOrderedSame);
    }];
    return all.count > 10 ? [all subarrayWithRange:NSMakeRange(0, 10)] : (all ?: @[]);
}

- (void)tick:(UIView *)window {
    [self header:window];
    Class cls = NSClassFromString(@"KTHomeContentViewController");
    __block UIViewController *page = nil;
    HVWalk(window, ^(UIView *v) { if (cls && [v.nextResponder isKindOfClass:cls]) page = (UIViewController *)v.nextResponder; });
    if (!page) return;
    self.page = page;

    // أول قائمة عمودية في الصفحة الرئيسية الظاهرة
    CGFloat screen = window.bounds.size.width;
    __block UIScrollView *list = nil;
    HVWalk(page.view, ^(UIView *v) {
        if (list || ![v isKindOfClass:[UIScrollView class]]) return;
        UIScrollView *s = (UIScrollView *)v;
        CGRect r = [s convertRect:s.bounds toView:window];
        if (s.pagingEnabled || s.bounds.size.height < 300 || s.contentSize.height < 300) return;
        if (r.origin.x > -10 && r.origin.x < screen / 2) list = s;
    });
    if (!list) return;

    // متابعة المشاهدة والأزرار تظهر في تبويب Home فقط
    UIView *pager = HVGet(page, @"pageView");
    CGRect inPager = [list convertRect:list.bounds toView:pager ?: page.view];
    UIScrollView *horizontal = nil;
    for (UIView *p = list.superview; p && p != page.view; p = p.superview)
        if ([p isKindOfClass:[UIScrollView class]] && ((UIScrollView *)p).pagingEnabled) horizontal = (UIScrollView *)p;
    BOOL first = horizontal ? CGRectGetMinX([list convertRect:list.bounds toView:horizontal]) - CGRectGetMinX(list.bounds) * 0 < horizontal.bounds.size.width / 2 : inPager.origin.x < screen / 2;
    if (!first) return;

    NSArray *items = [self history];
    CGFloat height = items.count ? 226 : 64;
    NSMutableString *sig = [NSMutableString stringWithFormat:@"%.0f", list.bounds.size.width];
    for (id m in items) [sig appendFormat:@"|%@:%.0f", HVGet(m, @"contentId"), HVNum(HVGet(m, @"progress"))];

    if (list != self.scroll || self.top.superview != list || ![sig isEqualToString:self.signature]) {
        CGFloat before = (list == self.scroll && self.top.superview == list) ? self.top.bounds.size.height : 0;
        [self.top removeFromSuperview];
        self.items = items;
        self.signature = sig;
        self.scroll = list;
        self.top = [self build:list.bounds.size.width height:height];
        [list addSubview:self.top];
        UIEdgeInsets inset = list.contentInset;
        inset.top += height - before;
        list.contentInset = inset;
        if (list.contentOffset.y <= 1 - before) list.contentOffset = CGPointMake(0, -inset.top);
    }
    self.top.frame = CGRectMake(0, -height, list.bounds.size.width, height);
}

- (UIView *)build:(CGFloat)width height:(CGFloat)height {
    UIView *view = [[UIView alloc] initWithFrame:CGRectMake(0, -height, width, height)];
    NSArray *titles = @[@"TV shows", @"Movies"];
    CGFloat half = (width - 44) / 2;
    for (NSInteger i = 0; i < 2; i++) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.frame = CGRectMake(16 + i * (half + 12), 10, half, 42);
        b.tag = i;
        b.backgroundColor = [UIColor colorWithWhite:1 alpha:0.10];
        b.layer.cornerRadius = 10;
        b.layer.borderWidth = 1;
        b.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.18].CGColor;
        b.titleLabel.font = [UIFont boldSystemFontOfSize:15];
        [b setTitle:titles[i] forState:UIControlStateNormal];
        [b addTarget:self action:@selector(filter:) forControlEvents:UIControlEventTouchUpInside];
        [view addSubview:b];
    }
    if (!self.items.count) return view;

    UILabel *head = [[UILabel alloc] initWithFrame:CGRectMake(16, 64, width - 32, 24)];
    head.text = @"Continue watching";
    head.font = [UIFont boldSystemFontOfSize:18];
    head.textColor = [UIColor whiteColor];
    [view addSubview:head];

    UIScrollView *row = [[UIScrollView alloc] initWithFrame:CGRectMake(0, 94, width, 130)];
    row.showsHorizontalScrollIndicator = NO;
    for (NSUInteger i = 0; i < self.items.count; i++) {
        id m = self.items[i];
        UIButton *card = [UIButton buttonWithType:UIButtonTypeCustom];
        card.frame = CGRectMake(16 + i * 170, 0, 160, 126);
        card.tag = i;
        [card addTarget:self action:@selector(play:) forControlEvents:UIControlEventTouchUpInside];
        UIImageView *picture = [[UIImageView alloc] initWithFrame:CGRectMake(0, 0, 160, 92)];
        picture.contentMode = UIViewContentModeScaleAspectFill;
        picture.clipsToBounds = YES;
        picture.layer.cornerRadius = 10;
        picture.backgroundColor = [UIColor colorWithWhite:1 alpha:0.08];
        [card addSubview:picture];
        NSURL *url = [NSURL URLWithString:HVStr(HVGet(m, @"horizontalUrl"))];
        if (url.scheme) {
            [[[NSURLSession sharedSession] dataTaskWithURL:url completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
                UIImage *image = d ? [UIImage imageWithData:d] : nil;
                dispatch_async(dispatch_get_main_queue(), ^{ picture.image = image; });
            }] resume];
        }
        UIImageView *stamp = [[UIImageView alloc] initWithImage:HVMark()];
        stamp.frame = CGRectMake(5, 72, 50, 15);
        stamp.contentMode = UIViewContentModeScaleAspectFit;
        [picture addSubview:stamp];
        double total = HVNum(HVGet(m, @"totalDuration")), done = HVNum(HVGet(m, @"progress"));
        if (total > 0) {
            UIView *track = [[UIView alloc] initWithFrame:CGRectMake(6, 96, 148, 3)];
            track.backgroundColor = [UIColor colorWithWhite:1 alpha:0.25];
            UIView *fill = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 148 * MIN(1, done / total), 3)];
            fill.backgroundColor = [UIColor colorWithRed:0.66 green:0.3 blue:0.95 alpha:1];
            [track addSubview:fill];
            track.userInteractionEnabled = NO;
            [card addSubview:track];
        }
        UILabel *name = [[UILabel alloc] initWithFrame:CGRectMake(0, 104, 160, 20)];
        name.text = HVStr(HVGet(m, @"contentTitle"));
        name.font = [UIFont systemFontOfSize:13];
        name.textColor = [UIColor whiteColor];
        [card addSubview:name];
        [row addSubview:card];
    }
    row.contentSize = CGSizeMake(22 + self.items.count * 170, 130);
    [view addSubview:row];
    return view;
}

// نفس دالة التطبيق التي يفتح بها صفحة السجل العمل
- (void)play:(UIButton *)sender {
    if ((NSUInteger)sender.tag >= self.items.count) return;
    id m = self.items[sender.tag];
    SEL sel = NSSelectorFromString(@"jumpWatchDetailWithId:watchingType:");
    if (![self.page respondsToSelector:sel]) { self.page.tabBarController.selectedIndex = self.page.tabBarController.viewControllers.count - 1; return; }
    NSMethodSignature *sig = [self.page methodSignatureForSelector:sel];
    NSInvocation *call = [NSInvocation invocationWithMethodSignature:sig];
    call.target = self.page;
    call.selector = sel;
    NSArray *values = @[HVGet(m, @"contentId") ?: @"", HVGet(m, @"category") ?: @0];
    for (NSUInteger i = 0; i < 2; i++) {
        id value = values[i];
        if ([sig getArgumentTypeAtIndex:i + 2][0] == '@') {
            __unsafe_unretained id object = value;
            [call setArgument:&object atIndex:i + 2];
        } else {
            long long number = [value longLongValue];
            [call setArgument:&number atIndex:i + 2];
        }
    }
    [call invoke];
}

// يفتح تبويب List ويختار مسلسلات أو أفلام
- (void)filter:(UIButton *)sender {
    UITabBarController *tabs = self.page.tabBarController;
    if (tabs.viewControllers.count < 2) return;
    UIViewController *target = tabs.viewControllers[1];
    tabs.selectedIndex = 1;
    NSArray *wanted = sender.tag == 0 ? @[@"TV Series", @"TV series", @"مسلسلات", @"المسلسلات"] : @[@"Movie", @"Movies", @"أفلام", @"الأفلام", @"فيلم"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __block BOOL done = NO;
        HVWalk(target.view, ^(UIView *v) {
            if (done || ![v isKindOfClass:[UILabel class]] || ![wanted containsObject:((UILabel *)v).text ?: @""]) return;
            UIView *cell = v;
            while (cell && ![cell isKindOfClass:[UICollectionViewCell class]]) cell = cell.superview;
            UIView *grid = cell.superview;
            while (grid && ![grid isKindOfClass:[UICollectionView class]]) grid = grid.superview;
            UICollectionView *c = (UICollectionView *)grid;
            NSIndexPath *path = [c indexPathForCell:(UICollectionViewCell *)cell];
            if (!path) return;
            done = YES;
            [c selectItemAtIndexPath:path animated:NO scrollPosition:UICollectionViewScrollPositionNone];
            if ([c.delegate respondsToSelector:@selector(collectionView:didSelectItemAtIndexPath:)])
                [c.delegate collectionView:c didSelectItemAtIndexPath:path];
        });
    });
}

@end

static HVPlayerUI *gPlayer;
static HVHome *gHome;

static void HVVelixTick(void) {
    static NSInteger count;
    count++;
    UIView *control = nil;
    for (UIWindow *w in [UIApplication sharedApplication].windows) {
        control = [gManager findControlIn:w];
        if (control) break;
    }
    if (control) { [gPlayer tick:control]; } else { [gPlayer remove]; }
    if (count % 2) return;
    for (UIWindow *w in [UIApplication sharedApplication].windows) {
        HVWalk(w, ^(UIView *v) { if ([v isKindOfClass:[UIImageView class]] && v.tag != 7701 && v.tag != 7702) HVStamp((UIImageView *)v); });
        if (!control) [gHome tick:w];
    }
}


__attribute__((constructor)) static void HVStart(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        gManager = [HVManager new];
        gProfile = [HVProfile new];
        gPlayer = [HVPlayerUI new];
        gHome = [HVHome new];
        NSTimer *timer = [NSTimer timerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *t) { [gManager tick]; [gProfile tick]; HVVelixTick(); }];
        [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
    });
}
