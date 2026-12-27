// HITVSkip: "تخطي المقدمة" + بطاقة الحلقة التالية
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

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
    NSString *typed = [[NSUserDefaults standardUserDefaults] stringForKey:HVNameKey(base)];
    NSString *name = typed.length ? typed : base;
    NSString *wanted = HVClean(name);
    if (!wanted.length || HVIsArabic(name)) { self.needName = YES; return; }
    NSString *query = [name stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet alphanumericCharacterSet]];
    __weak HVManager *me = self;
    HVJSON([@"https://api.tvmaze.com/search/shows?q=" stringByAppendingString:query ?: @""], ^(id json) {
        if (![me.key isEqualToString:key]) return;
        if (!json) { [me report:@"تعذر الاتصال بقاعدة التوقيت"]; return; }
        NSString *imdb = nil;
        for (id item in HVArr(json)) {
            NSDictionary *show = HVDict(HVDict(item)[@"show"]);
            // تطابق الاسم تمامًا حتى لا نأخذ توقيت مسلسل آخر
            if (![HVClean(HVStr(show[@"name"])) isEqualToString:wanted]) continue;
            imdb = HVStr(HVDict(show[@"externals"])[@"imdb"]);
            if (imdb.length) break;
        }
        if (!imdb.length) {
            me.needName = YES;
            [me report:@"لم أجد المسلسل، تأكد من الاسم"];
            return;
        }
        [me fetchTimes:imdb season:season episode:episode key:key];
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

static HVManager *gManager;

__attribute__((constructor)) static void HVStart(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        gManager = [HVManager new];
        NSTimer *timer = [NSTimer timerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *t) { [gManager tick]; }];
        [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
    });
}
