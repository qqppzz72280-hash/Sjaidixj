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

#pragma mark - صفحتي (تصميم رقم 3)

@interface NSObject (HVProfileApp)
- (void)handelUniversalActionWith:(NSInteger)index;
- (void)toHistory;
- (void)collectionView:(UICollectionView *)view didSelectItemAtIndexPath:(NSIndexPath *)path;
@end

static NSString *const HVMyName = @"𓄹TOJI༒𓄹";

static UIImage *HVMyPhoto(void) {
    NSString *b64 =
@"/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAYEBQYFBAYGBQYHBwYIChAKCgkJChQODwwQFxQYGBcUFhYaHSUfGhsjHBYWICwgIyYn"
@"KSopGR8tMC0oMCUoKSj/2wBDAQcHBwoIChMKChMoGhYaKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgo"
@"KCgoKCgoKCj/wAARCAEsASwDASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUF"
@"BAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVW"
@"V1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi"
@"4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAEC"
@"AxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVm"
@"Z2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq"
@"8vP09fb3+Pn6/9oADAMBAAIRAxEAPwDyUqMVDIKmbioZDwcVxkkDHBppfFOf5aiY0xocrfNVgtwKpB8NzUvmZHBpFEzN2FJuB61G"
@"DmkzVIklFGOcUwPinI2TTAsxAd6sxj0FVEz1q3EeOaQywqepqRV9qYpzUy9KlkjduOlPGRzSheau21hNMMqhA9TxTSBIjt5cGtFL"
@"nAqP7CkX+tmVT6ZqW3tYZWwjlvcVVirEE9w8nygZqB7R5F+ZSM+vFba2WBtiIB/vGmDS1Y5uJwfpTsM5qTT3VgVP50+3hHmKJF4z"
@"iuqjsrOIZOTSvLaJxFGmffmjlQWKVvZ2yAgFWb0PNTxxQg42W0nsAQf51IZUdzlQKq3tsAQ6d+1JhYkksoJiRbsI5/7jdD9Ky5Y2"
@"jkKyAqw7VdinJjMco3YHftT7gfaIfmx50YyG/vCpFYy2X3NBTinA5FK3SgREF4pce1LS0FDQOaeDgUhpOMdaQDw2eB2qSM5qBDzU"
@"8fSiw0TocU7JxTVHGadg0rFCM2OtRljT3yBg1CetUhHGM/qagdz6012qMvkUEpDi+Rg1XkYj6U5jUcmSOtA7DC/PJNSIxqFhT4zx"
@"ikJ6FpD61JgGol6irMMfNUiR0UOQOKspa8+lWLaLgcVeRBkcUhmelvgc0/YRwBWj5YpDGO1K5JTQEEZq7CqnHFRLbyStiNT9T0qz"
@"HHLBIFijMh7yH7op2KUTXsrVY4xNKoA/hB6mrDT+ZwXCge9ZjyXJQKkyFupLHGKdFOF/4+poPzq0i1EvlkAzDamZv7zcCnq10w4j"
@"8oHqEAFV4b23C4SZfwBNTkmUZjuAp9xinoFmTIrqfmwq+pbJps1zsGIwM/3jzWfPBc5zlJM+j1GvmxgiSJ1/HNAWHzzO4JPzfjWf"
@"Jcx5wyYP1xUs7gDK1mXLLKcE7H7HsaQy/BdNE4ZGLKDyCeRW9HOs9uO5xkGuBa5khchxgj9a3NG1EMMEik2OxrSLls9+lCEqsR99"
@"v4U9HRpCKlYDaAF4HNSKxkStsldecA0gcEdatTxxvIxIwxqpMixn5TQS0KWFPHIqsGqVHoEPbpTcgdqGY0wtQBMpFWIyoNVENSI2"
@"DTAvx8jrTjxnvUCOPSnlqRSGy8ioD161MzHFQsRmhCZ54XyetDHIqu7elCuTxQNEwNNY0nakoGKOtKVx0pB0owT0NAmiaFs1ftzz"
@"VC3U5rUtU5FNEM1LYfKKuouOtMsYd2AeKuSNbQYV3yx7DtRy3BEBAzViGCPIYyoR6VXe8txuEe1mHZqzJZmlYmF0Q56dKpQtuOxf"
@"vrn7HKok/e7uhBwAPpVRriOZwUkKN6bqrm1urwbWRsjoxPFVLjSWhXM04GOwOTVWNEVtX1e7jm2OH8ocDaM1Xg1FnO4Q59yOar32"
@"px2ZKxwmUDu7ZrDvdYnuScBY19Fo5Ww5rHXRavPjEYVMe2TUv9vupxMz/XYcV515j5J3H86ngv7mH/VzOB9cin7MOc9DTXpD/q5F"
@"K+zc0ja7OQfnb884rg2uvtPLjbJ/eXjNTQXzodshyPXuKHAV0dc+tyBMiTHsehpI9Yil+WfaM9xXHrOzMysciqxkZSVz0NLlC53t"
@"zKksWA6vx8rA/wA6z9Lvil0yhsjNcxbXk0eQpOKu6bvacuR1qZRsUnc9Fs7zzJQd2OOa2YZt/c1xmnFg+T0FbkGowpxh/wAqVhM3"
@"DFubIO7271SuomVSxBx9KSK/jYdwferUV6uxi3KjrkUWQjGLkGnLJWiTa3uQAEkPcVm3MD20hB6UGbTRKHzQWFV1c04sTSAk3+9P"
@"WSq3NPRqdgL0UgxUwcEcVRV8cVIjkmk0UmWS2ajJOaUdOaYetCEzzdziljPNMc57UAkYpFFgkUbc9KiDZFWIOaBjo48irEcIzyKk"
@"iQYq1GnHSkJkUMHNaVnayMflQketRQLzzWvZHyxkHbVIjcsTyC2ssLjcOtc5eXL+Z5oJz9eBV7WrnyssrKwb71czc3qOOWArS5aR"
@"pPKsiLJc3KMvpjkVBJrVvbr+4gDMP45OaxEnRC8bkFT0NROse75Qz/U1N2Mu3ev304IVmKnsOKyLm7vCuXkdR/vVYml2LjIX2HWq"
@"UivMeFJz3NUmOxTklkbO5mP1qIAmtaHTmfGQa0rfR/VarnSGqZzQhY9qetu3oa69dJUL92nDTAB92lzj9mjkRC4IwKf9nkfopzXW"
@"DTlP8NWItPUfw0uZj5Eclb6fM7jg1oLokkjZIrqYbMAj5a04LMccUrsdkjkIPDxyAa2LXR/JUfLXUQWi9xVhrUbeBTSFc5h7YIM7"
@"iuPyqoxYSf61SB2xW9d25wRjFcvqsUls+/J2mkxWL32sR9WBPpQ19cTlUWTyY/QDk1krIjgHOPUVNJ5kSAnLwt/GvUUhGujBWDL/"
@"AKwfxE8Vu207XtuIrlAJMfIQfvVw4V0YM0hMTcCQdvrS2t5dWWoeVM7YYgoxP8qkLHTspRyrZBB5p4wRVu5Xz4IroDDOPmHvVYDi"
@"qMmhhHTFOUUGlHJoESJU6cmoVHSp04p2GiXFNPWlpp61AzzM0mKVutGM0hi5C1atyMiqhGSMVYh+8M0gNaDk8cCrca9MVRt2rVtI"
@"yzjgmmJkkURJ9qsXB22+R0FXo4v3WwgBh39ay9fika3Cxnbjk81SQkcj4gfeWKsRjjrXMPLJnG8mr+pFvMYOWOPWqlpbNcyEJ0UZ"
@"NbQtbUbH2plnYJnOPatu30maRR8xxWroGkIkAJX5z3rfjgVPlxUyLRzSaLGgBb5m96sR6aoPC10XkBjUiW4z0qC0ZFtp444rRjss"
@"Yq/HCo7GrCRD0NFh3MxrQAdqYLU9gK2DEP7ppvlgHpTC5kG256YpVt8djWkyDPFOWNaQXKSwlR0/OrUaEduKmCZNTxx+h/CmFxIS"
@"PWracjmq5Tbzg1LE3v8AhVpkMS4tldelc9rdgHgcYBOOK6lDkYIqtfW+9DxQ0FzySeJo+RkFTtYVe0+7KboZxuRv85rU1SwKzS4H"
@"UHpWRCglQp/Gn3fUVmwLfli34+9bS8EHtVW/+W0WOTlomHlv3x6VYYsYyJFKnHJ7N/8AXqrqEqzW0G05Abk/0rNso7mxcS6Pg9VA"
@"5qDtUelSEaUqN/FgmpSMcVUdjKW42lQc0Cnp1qiSZVwOlSKCT0pFJxUsfNJsEKVzTDGc9amzxTc4qblI8wdMVEWx1qzIQ3SoJEzQ"
@"Ainipk6iq6rzViPhhSGX7d8EA1t2ExDAAmsCHrWnYsPNAJx70Es6NLtsfNyRWfrDb7c7RVtIwik5yPXNZ91/pAeMHAHJxTCKOH1K"
@"Ilyc5zVzTLb7PCgI+eQ5P0qxdRK0vlquOeTUkwCTJzwBxWsXoUzptMXEK4NXmjO7IFZ2kt8ignJraQZ+lFxohSPmpRtHvT9nNOKq"
@"tIpDQSMcAfWp0J45FVmmiX7zCkEsZ5VxQM0O1RucHriq0dxjgmpTIGFADWb5utO69aikIBA9ad5gAoCxZRRjkU4qg56H2qmbkZ4N"
@"KJlY/M1AWLQkIPDbh6U4SqT8w2moEETcBsGpxGQBjDUIRPCct1yKmkAKEGqcAw/GR6irEjEKcVVyTndTjC3Psc5ritSia0vzt/iO"
@"V9/au11J8zrnpmsTXrNZ1ZejpyDU7gVI5YZ9PlJJVwPu571RsLZnk+Zt8W4BlPWo7XIfbL8rDj610en2yTRKkQCEHLe9ZtDuX9iw"
@"oI1wVAppb2p0wKyEEYxTavYybFHr2qVBzUaipoxU3ESjpUkZxUeMChTxUtjTLG4HpTaYrZNOJzQUmeakelBWkU5PNS4GKYEJQ1LE"
@"hJ5oB5xU8dAD4xgirtueaqKMirUPFIls2raTMeM5qCFhHBK5AJyaghkKnioNVkMNozKeDQOLMW6uh9qbbjI61M5ErxgY7VzjTlpW"
@"bPU1oWtwfPi56GtLWKZ1+ly/vsenArpEf5AO9cXoMxl1Er6c11+cDJoQyVpBGCWPArHvL6R2Ijztpl/cySz+Wv3R6VPDbptGRQWk"
@"YN1fPG2XzVYauAeJK6trG1dMOoJrK1DQ7dgWQKD7UDRStdXJYAtkVuWl6HXrXHT2v2STGeK3dDxLj5uBU6laG+0pcqahubnYvNa1"
@"vaxmLLDtXP63GEJ2nimwRnXOrmNiMVVHiA78HpWdMpkcjtmp7XTkkYEimgaNOLWlZsLlT7mtrTdVkBUO2VNUbPSYSo3AVbbR1K/u"
@"mKkdOaCWjqreVLiIOv3hUjj5Ca5nTmubOcIT8nvXUK3mQggdqLkNHNXw8wsB1VgayNWm23ZIPG0Vq6iTDcOD3WuXv5N7q/ON200u"
@"YLErQrcKGXG7qCKnsZnh5BIweaw47v7I7bmOwHitG21CO6BEZAZhhiO9D7iOpnlE8cb8ZI61GAMVDbp5NtHGMlQODUyUGT3HqOKk"
@"UYFKg9qkCZqWwuMDUdqk2Umw1NxXIslTSiSpClMMdMtHnGc04MOBUKNxzUoOaYiVRyMVOnUVXQ4Oasw8nNA2ydV5FWIl5qKOp04N"
@"IksIOai1WMyadMF6gZqaMg8GrMaCRWQ9COadxLc8uLbW981Ygm2zoc96bqkLQX06EYw5qG3VnmRQOSRXRZNF9TufCEe7UZT6Lmuo"
@"u22jvWR4Sg2z3D9sACte/GQayNDNRhuLGq11qe1tkZHHUmpJ42WFtuSx6AVltoksnzzzFc84oLTGXetpCPmd2PotUZdXeXyzGpIc"
@"44c5FX7nRYpgql8Af3e9SWejWlsQTuYg5GTVqxGtzIE73G6NmO70brWl4eimhuwrZwT3rZi0y2dvMaDceoJq/BbATKxUDHSpaNLn"
@"QWiDyMe1c74ngbyzsrpLb5Yxj0qlqduJhzQ1dCPN5opLdd0uFz0JqGOeTBaNpXxyccAV2N7ACPmiVtvAyKzvs8LhlC7SevvSH0MS"
@"18QBCB5jhv8Ab5FbuneIjvQS42sfvDoay5fD1u77ldlPuKsL4eYqohfIA6etDStoSm+p3CBLmASKQeOtaGmMTFtbnFcv4aeaOCSC"
@"UYki4Oe9dJprgkkZyeopIJGR4pj8sbx3Brh1uF2fvPuk45r0zxLaia0B9K8uutvmSQyLhu3vQ1qTcGjVnMb4Kt0q1pOlNFdblPyH"
@"r7VmWkplTYOSDwe4roNJklWUI4YN/Oh9gNlQV+U5wB3qxH0FMllUoAfv96dGeOKTMnuXEHFTKtQRdc1ZjNQyWOEdKIh1qdFGKlVc"
@"dqm4FbyRjpUZhGav4FJsB7UrjPE061biGRzVWMZarqKNtbMYqgVOh5qJR2FSxqSaRJOCcVKhqNU6VMqDNIpE8Zq7AxLDtVSNMGrc"
@"IAYU2JLU5zxTaQ3l60ln24YHrmsjSbJhfAyDGwZx611iW6nXmRh8pUmmzQKFdgmHXjIFVGT2OmcEtjT8N4WKQ9+9bGwO3SsjQ/kt"
@"zxyTWzEcHNMglFsp7Cq9xZo/XNW/NwKN6mmBl/2YhPVsVPDYRx/dXPuavp16cVKpFUkBTaEKvakji5zT5pN0vlrye/tUqBQACeaH"
@"qNaE8OcYp7x7gaajoOMip1dPUc00gMuW3DAg9aoPYLuPFb88YDcd+lV2T1FSxmKthk8HFW7WzZCPm/SrLLg9KkjkC9aQiQWSGQSl"
@"QJD3Hep4YRHJupIpwcDOasA5PHSnoJkWqsBaZPTOMV5p4htFLswB3q2QR6V6Frsnl2JPvXMXUSzx+YccjGKkSRyFtBsmEiceoPeu"
@"t06LDRuSCtZ2pWJiso5l42vg/jWvGyxWEIxhmXOahvWxrKNoXI2bdO5z3qzEcAVSQHdkmrkXamzlLaGrMRwwqopAqaMioYjTjIqZ"
@"TxVGNverCtkCoYE9OB4qFWxUgakOx4vEKtp0qKaCS1uHguEKSocEGpE6VuwZLGvNWIxUSip07UhEwFOGM00dKBSLRZQ81PE2KpKx"
@"BqzGc96Y7E8i7dUSUD/lkarvO0m5APvCr8ah2jbqcbTWV5n2a/UN03ULQ6tJRNXRwWiOe1ah4GBVexhEUkuB8pORU0xxk5qzFCEl"
@"mxmrEQCiqUcgz61MJM0FWLe/jmoLi8ESHHWonk2iqscDXEhZs7ad2PREc+pLa2zyMfmbk1iweI45psCYhvQ1Z8S2Uuz90hZSOQK5"
@"+00LDebIGB6gHtQn3GdLFq7l8E1bu9chtIFaeYKx6L3rnEhYXaAg4qxqWiJf4kJKuKSY3Y6zTdXi1K2+RslRkGrsU4deeorkvD9j"
@"Lb4RQwUcc10Ko0Zz2oVyZWuaDEEcCq0gz04NKHIHFG7JoFYjjLJIOa1rRtwrKY8ir1i3HJoE0R68ge3RT0zXMvOI2CYzgmul1xJJ"
@"ZbeOPofvVy+thE1IrF90AA/WobKgi1eAXGizDGCGU/rUd6NjRJ/dQVZtYi1htbpI4FQ6jhrt9vQcULcVZ+6kVlOKsxHvVQgipY2I"
@"HWm0cxdB49KesmDiqyNnqamGc1LQFuJ+Kso/SqkCMa07W13FeDWbsCQsSs1WhEcd6u29mR2q2LRsdKV0VY8miWz1uwia5u1jvohh"
@"mccsP61VutDliiae1dbmEHnb95fwrnh2q/p2qXWnTeZbSEdsHkEV0Ej1fHrmp43xjNa1rNp+uFmvIxb3PcxHAf8ACpx4UkM++O6U"
@"Wp5BYfN+VAGQHFOBzWrd+HRAy+XeKwJxyuDTh4Zv2XMLwyH0D81NikZNaFkivxtyfrVK7sby0YieCRcflVrTYsoztnjtQM2LeHqo"
@"Qrj5vrTr3T7NnEkwO8849Krafe+RqEQkPyEEH0FXbho2cu5BJqmaRbFhI2/L0I4qC5bIxUkMqvEWHTJAqKXk9OlMaIoQf1qxwo9a"
@"SNPkGKmjjyfmoQ7kUcRkbLHir0QVEwAKhZgqkDiqrTtuKrkk1SYnqWp1DA55FUpoAVJxU4IRN1w4QehNR/2rZhtpyfehsaTMsW4+"
@"0A1qW0YXrSte2C8g5NSw3dpcEAOIz70immW7cKvBAqeSNWTpVdkKYZWDJ6ilSbBINX0MyNRtJU9qUYPNK43AletRq2M5rNlofjkV"
@"btBhqrgA47VatR2pMlli5dUYMxA4rFj0SO7uGMr7XYkgg1b1qRPMjiY438VHZRNA6OHJANCBXSHtbLa2yKW3GNj+dY9wPnJ9etdH"
@"qoXChP4jurDuUxSe5m3czXGKYDg4qxLwKg4pisSoauwDdVGPk1pW3XmkxWNKzjBHvW3ZxcjjFZVmMHit206isJAaVvFkCrqw5HSo"
@"7NQw6VrRw5QcVAz5NAJ7VIqk1Lsx0qSNfWusVhLSd7O4SZFBZDkbhkVoy6/qEsQQzYIOcjrWeVz2oKY6UCsasfiHUBC0burlurMu"
@"TUEOqXME/nI5D+1UNpo+tA0dPa+L51wJ4VlHcmtVfEdjMP8Aj0Xcevy1wfSrtkQW680hnW3V9pzWjSzWUeB0CnkmuUvPFUMczK2n"
@"nYOBiQ5q5aBpTKj8qRxXPa9Z8b0GCOtOLV7MtaHdaHdW97pcc8cTRqxPyls1afymB++DXO+Dpv8AiRKmeY3INbsTbhTaKRdhWLau"
@"HYfUVNL5aL9/n6VVRhxTbmYMuAQKAKt5cxoCftEYx2PFYd9rTwIfsxR2PdDk1spYpIxaUBvrUiwQW5JWGP8A75popaHFSXt9L8zR"
@"TPn2NU5Lq8VuYJB+Fd818kecIAPpUD6nCxwyIfwp6F2OFGo3Kn5onA9wani1jHDZB967E3Fo+QY1I+lRTWWm3Q+eJAfajQZm6d4g"
@"e3K874+4roodSguFDxtyeo9KxZPDtm6/unZT7GmQ6K1k26OZiPQ0noS0jrIpQw4qUcjIrK04sAFJzWrHwuKRD0JVyUHSrdqQWGap"
@"LgDFW7ZhmpbEc/4od31SNYT80Y6VJpd1LMhHG0darX+ZtQnmHVG4+lT6Nt8lyO7E0kJvSxoyzbyCx6DFVbh1YcVPKgZfl4qnIpBx"
@"R1MytL3qv3q0461Aw5qhofFV6A1RTirEbcUmBs2kvOK3bOXhc1ykMmOlatndbduTWU0I7WzlHAraif8AdiuT0+fJBroIZ/3YrNxG"
@"j5raI+lOEeKvmPNRmPBroKsVxFmhosCrKinY9qBWM94zUJQ5rSdKheKgLFLaamtlbdlOo7UMnNXdKTZcozDI71RJd051iUhBud+u"
@"e1Z/iKExW0jNwX/hrqoY4Rloo1ya5/UoZL/UVjfiNOTU9blplXwyrW9nIjdGO6ugt5cjNRWluoEiqBgKBVaNjG5RqspGlJMBnnmo"
@"FkLHJqrJJlutSRHNAzRjl4pWcMCCKhiU45qysYAyaYXMq5hLZxWRcQsjZrsBFGRyBUclpbsMsoosO5yULndjFaduuRyK2F0+2IyF"
@"Ap32GNfu0WC6KUGEIyOatEhlINSG1HUUxoioNKwXIYjsatCOUbeKy5M5zU0DkAZNK4GiJOafJOIYZHJwFGaoGXHeqOvXDizSNQf3"
@"px+FQxCQM0sYC/ec8+1ascSxIoA6elVNKiVLYOR85FWTJ2oIbJDJ2FROc8mkzQelMkhYZ5qJ1qximstCYytnFSRNk4FDJVuxt9zD"
@"IpiJrW3eQ8Cti0087huqzp9uqr0rVhT0qWNIS1t/LHFakb7UAqONMinZA4qWB4wseRTGizV5U4ppTnpVlFEwY6Uohz2rQWPI6UeX"
@"ikIoeSMdKY8PpWgVpNmaAMv7Pk/dqxDBjkCrqw+1TRw+1O4rC2uUXmoZwPtIYjAYYJq2Ex0FWILT7SCpXAHOfShJt2QbFGyXCSnt"
@"uqhfx7ssvDDpWztiWJhA29QSM+9ZcwwTmtGraFrUyfOxwwwwqxb3I71BdxhiSBzWZJK0Tcj60gOpiuRgHNTLejkZ4rlUveMg0SX5"
@"HemK50/24ZPNMkvMgc1yTajtbrUqX+4daAudVFe/Nycira3igDJrj0vgO9P/ALS+bBbIouM7I3gCgjoabLMG5rnLS8ZuONp6Vba9"
@"AUgEE0guX5nUDJNVxOFBrMe4kkPGav2Vq82Hk4SpZRYtd0rZP3as6lAJlhHQoMinwKFYKBV14oywLnAAxipJZDDGBAoHYVEVwatM"
@"4UbUHFQ9TQQNAzS7aUU4UAMIppUVNikxTAgCfNWrp8fzLVEAZrUsB8y0gN+zi+Wr8KY7VDZgbK0IwMUhofEMDpSNGCalUfKaTIHU"
@"0IDyTZxjFNVOanAyads9KoCAJTmSrCxn0p3lE9qTAotFQI6v+QT0FKtu3pSAppHzVmOKp47c96spEB1pgVfIzxWrJYtF4fuWUYld"
@"CQfwqG18qW8itg6mRzwo6100irt2Y4AxiuzDUm1dmNSdtDybwnI0mg5kJ3CRgc/WpLnua1rzT10u7ngjXEUjGVPx61k3Q61lNNPU"
@"6KbTRmydTVC5TdV+U8mqzcioKaMmWIqeKryo5GVP4VpzKeaqlMc0XJsZUgctytOUuKvyICDVcoVNFybDAZO54p6hj9acgqzbRhnG"
@"aG7BYtWKSDHzGtFIivPU1JaRAYxV5Yc9qhs0SEs7UsRkde9bBAjQIoosYcJkjtSScvQA+2XMoqaU4Y0lsMEmiTk0mRIiJoUnvQRQ"
@"tBI4mkzQaSgVyQdKM0meKbQFxwPNadodpGKzVGDV2Bsc0xHRWU+RgnpWpDMNvWuXt5SG4OK0oJicZNIq5tm44xmoTM2etVkfjmmt"
@"KM9aYjhFNSrUK1MlOw7lmLBFWEUVDEKsJSaAUIBUiqMdKbTx0qQFC5HSsTxRqn9m2uyHHnvwPYetal/fQ2Fu0kzDgcL3NeZazfyX"
@"11JNIc56ewroo0ubVkSlbQ7n4WQC4+26jcEyXG7y1J7Cu7kIUivPfhRcYsr2D+MOGruZXbAB616sVZaHK9ynr9gL20JQfvUGVPr7"
@"V5/K2dwbhgcEHtXpUc3BBrkfFelNG7Xtqu5T/rEH865cRTvqjooztozkpx1qm7YFXZCrrkGqkhGCK4TrRWc5qCTjpUxHzc0MuRUi"
@"ZXxlagdDV3ZgcVGUNBJWRDnmrNvw4pViFSImDTGkbNmR8tbFsoYgAVgWTYIFdFYdjU2Gaca7Y/wqo4HmVaJGzk1XdeaoVyxaorOF"
@"LBd3AJ9aZMjRuVcYIrK1i8+ytboDy5yfpXQ2Dpq1oIiwE6j5G9fY1fs7q5nJu5mNnPFAobcjMrjDA4IpME9KytYm48CgjmlQU/HN"
@"Ahu2lC0/Ap2zjrQK5Hipo3xTCCDSHpQFy5G/oasxy4GcmsuBjk1YDkZoY7mkt6ynk8U77Yp5rKYmmE80guZ6tU0ZqAKRViJau5Ra"
@"iYZFWU5qvEpFWEOOT09aW+wXJQBVXU9Rg06DfK2X7L3NZWteIUtt0VqQ0mMFuwriL/UpLhy0jFj6muinQb1kZyn2LGtarNfXBkc/"
@"L2HpWHPLnPzc0S3BdeeKqEjPWuxLlVkZt3On+H+r/wBm6+iyv+6n+Q+x7V7I7gkYPJr5yaXy8MnDA5Br2/wfqQ1PRbW5Zstt2Nz3"
@"FaxZDRrSq4bIHFOEiuhVh7EGpGcFie1VyyFiTQ0FzkvEvh9oA95YZMfV4h29xXJswbtXsCfOu0AYI5rjfFXhkxq13p689XiH8xXH"
@"Wo21idFKq9mccwB7UmwY9KUZ6NwR1FSD3rkfY6iuVwaNgqZwDmmKvvSsFiMCnotO8vFOAAosBPAMMpFdFp+QgJrn7Y5YVuWz7VAo"
@"EzSeQADFNY96qCQl8Zp7SbQSaaFY5Lxbfga3DEeiJ/OtjwzqDLKmGI7iuR8QnzfEYbPDACug0ZfKJkxwK6Y7GTO91m3DxR3sX3ZO"
@"HHo1ZijitfRpBe6bPbnkum5R/tDpXOW+p2sjMjNskU4IbsayqU3e6MzRQcZpQKISrr8jqwPoalCetYtNANRcmpdvtTkQipgOKkZW"
@"K+1MZatMu4UzaaAIEXbk0HnrUjioWyKYrC5PrTSTmo2cg0wvQFhypU4RUG52AHqTWDea4kfyWgDHuzdKwb7UrickySkj0rrjQb3E"
@"5nXX2uWtrlYz5jjpjpXNajr11c5Afan91eKw5J+M81EJMtzmt4UlEhzbJpZWYksetVZScHFPckmopRxya1IKzA45qI9Kmk5HXioX"
@"wBSKRDJjFd/8LdVEUk+nychvnQH1715+4HvV/QL3+ztZtbkE4Rxn6d6IuzHuj3rzPUcGk4J+lTKqzQK6YwwDD6VG0ZUjI4rVmY9X"
@"MeG5p0col6/rUZQnFD5x8owalgYHiTw0tyGurFQkw5ZB0auIZHjYo4KsOoI6V61HcFcBhz61la9oVvqiGWEiK5x1HQ/WuarRvqjp"
@"pVbaM85xxTQMVcu7SazmaG4Qo4P51CB7Vycr6nUncYFzmo3yvaplBBpG59KkB9q3IPeteA8c1k2o+fitWNsgUCJQTniorqbYhJNP"
@"kbauaybyctnvQhHM60T/AGjDIOpNddoC+ZasG5JrjdYfDxnuGzXZeG2zbg+gzXTAykdd4SYxzxk9N2DXGa5aKdVvRG2CszZA+tdp"
@"pBSFGdjhQc59K5Hxay23iaWWBg0N2olXH6/rXQkYyMOO8ubR/kkYY962rLxJcRgeaBIPeqVxBHKuW6H0rNmjaFsLyvrQ4RZNz0Cw"
@"8QWdwQr/ALpvetqMrIoZHDL6ivI1lZTmtfTtamtyPLcj2Nc08PfYpSPSClMIwOaw9P8AEscoC3CgH1FbMVxDcDMThvaueVKUS00M"
@"cZ7VBIOKttVeUVmBTcVCc1PLxVd87qYHDF8Dmqcs3zEZpzscmqE5+avXRgSPJ2zxUbXCxyKT0qE1Dcj5BSbsNF1rxGb5TxTWnVh1"
@"NY4JU8GrKSMRUKZTiW3kWoJGLH5elMbtQGIWruKwrHimUq89aKkEe4/DjU/7R8ORIzbp4D5bDvjtXTvHgEN3ryX4Q3UsWsXECt+7"
@"ePJHuK9fHK8811LVGbRm72SQq3apUIY5p92ikZxzUEYx0qLATmNHHI5FRmBEO4tgUbyCuKklAYDNFgKl/ZWmpwmOdeR0cDkGuG1f"
@"SJtMmw4LRMflf1r0mGNQuMDFcxrly82tmxfabbZnbjv61z1aSaujenUcTjCnNRyJxxVy7QJOyL90Gq8vArhasdSdxlucMK0YTxWd"
@"D9+rqE4pFDrmXEeDWLdTYBq/dk7TWPeH5aCTE1N97Ansa7HQy32aEKOCBXEXZ3SBT0Jr0PS41jEaqPlCjAropmUzo7tgmiSCPqcb"
@"vp3rk/EcPnaMtyM+ZZuB9VauvijV90bZ2OhBFc+6BtH1BG5XyX6+3SulbHOzBspfNtxk8EUk5CDpuWs3RJXMagnitOcdD60IChKy"
@"4yg/Cq7sRyDip3QBiRmopAMUMTY+3unU9a2LW+ePBVyG+tc50ORVqJ2yOaLXBM7ay8RSx4WcCRfXvW3bXtveLmJxn+6eorzxWO0V"
@"YhnkRgUYg+1c86KZSkdzOhquynNVNGvJZxtlIYCtGRRurmlT5TRH/9k=";
    NSData *data = [[NSData alloc] initWithBase64EncodedString:b64 options:NSDataBase64DecodingIgnoreUnknownCharacters];
    return [UIImage imageWithData:data];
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

@interface HVProfile : NSObject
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

    UIImageView *avatar = [self picture:HVMyPhoto() frame:CGRectMake(width / 2 - 52, 92, 104, 104) radius:52 in:screen];
    avatar.layer.borderWidth = 3;
    avatar.layer.borderColor = HVAccent().CGColor;
    [self text:HVMyName frame:CGRectMake(16, 206, width - 32, 32) size:23 bold:YES in:screen];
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

__attribute__((constructor)) static void HVStart(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        gManager = [HVManager new];
        gProfile = [HVProfile new];
        NSTimer *timer = [NSTimer timerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *t) { [gManager tick]; [gProfile tick]; }];
        [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
    });
}

#pragma mark - صفحة البروفايل (التصميم السينمائي)

@interface NSObject (HVProfileApp)
- (void)toHistory;
- (void)clickLogin;
- (void)uidCopy;
- (void)handelUniversalActionWith:(NSInteger)index;
@end

static UIColor *HVAccent(void) { return [UIColor colorWithRed:140/255.0 green:72/255.0 blue:135/255.0 alpha:1]; }
static NSString *HVAvatarPath(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/hv_avatar.jpg"];
}

@interface HVProfile : UIView <UIImagePickerControllerDelegate, UINavigationControllerDelegate>
@property (nonatomic, weak) UIViewController *owner;
@property (nonatomic, strong) UIScrollView *scroll;
@property (nonatomic, copy) NSString *signature;
@property (nonatomic, strong) NSMutableArray<CAGradientLayer *> *glows;
@end

@implementation HVProfile

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = [UIColor colorWithRed:10/255.0 green:7/255.0 blue:16/255.0 alpha:1];
        self.clipsToBounds = YES;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _glows = [NSMutableArray new];
        NSArray *colors = @[[UIColor colorWithRed:0.34 green:0.15 blue:0.40 alpha:1],
                            [UIColor colorWithRed:0.42 green:0.15 blue:0.31 alpha:1],
                            [UIColor colorWithRed:0.16 green:0.11 blue:0.34 alpha:1]];
        for (UIColor *c in colors) {
            CAGradientLayer *g = [CAGradientLayer layer];
            g.type = kCAGradientLayerRadial;
            g.colors = @[(id)c.CGColor, (id)[c colorWithAlphaComponent:0].CGColor];
            g.startPoint = CGPointMake(0.5, 0.5);
            g.endPoint = CGPointMake(1, 1);
            [self.layer addSublayer:g];
            [_glows addObject:g];
        }
        _scroll = [[UIScrollView alloc] initWithFrame:self.bounds];
        _scroll.autoresizingMask = self.autoresizingMask;
        _scroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
        _scroll.showsVerticalScrollIndicator = NO;
        [self addSubview:_scroll];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    self.glows[0].frame = CGRectMake(-w * 0.7, -h * 0.25, w * 1.7, h * 0.7);
    self.glows[1].frame = CGRectMake(w * 0.3, -h * 0.05, w * 1.3, h * 0.6);
    self.glows[2].frame = CGRectMake(-w * 0.8, h * 0.6, w * 1.6, h * 0.6);
}

- (NSArray *)history { return HVArr(HVGet(self.owner, @"historyList")) ?: @[]; }

- (NSString *)userName {
    return [[NSUserDefaults standardUserDefaults] stringForKey:@"hv.profile.name"] ?: @"𓄹TOJI༒𓄹";
}

- (UIImage *)avatar {
    return [UIImage imageWithContentsOfFile:HVAvatarPath()]
        ?: [UIImage imageWithContentsOfFile:[[NSBundle mainBundle] pathForResource:@"hv_avatar" ofType:@"jpg"] ?: @""];
}

- (void)refresh {
    CGFloat w = self.bounds.size.width;
    if (w < 100) return;
    NSArray *items = [self history];
    UIView *header = HVGet(self.owner, @"universalView");
    NSString *uid = [(UILabel *)HVGet(header, @"uidLabel") text] ?: @"";
    BOOL guest = [(UIButton *)HVGet(header, @"uidCopyButton") isHidden];
    NSMutableString *sig = [NSMutableString stringWithFormat:@"%.0f|%.0f|%@|%d|%@",
                            w, self.owner.view.safeAreaInsets.top, uid, guest, [self userName]];
    for (id item in items) [sig appendFormat:@"|%@-%@", HVGet(item, @"contentTitle"), HVGet(item, @"progress")];
    if ([sig isEqualToString:self.signature]) return;
    self.signature = sig;
    [self build:items uid:uid guest:guest];
}

- (UILabel *)text:(NSString *)t frame:(CGRect)f size:(CGFloat)size bold:(BOOL)bold in:(UIView *)parent {
    UILabel *l = [[UILabel alloc] initWithFrame:f];
    l.text = t;
    l.textColor = [UIColor whiteColor];
    l.font = bold ? [UIFont boldSystemFontOfSize:size] : [UIFont systemFontOfSize:size];
    [parent addSubview:l];
    return l;
}

- (UIButton *)button:(CGRect)f action:(SEL)action tag:(NSInteger)tag in:(UIView *)parent {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = f;
    b.tag = tag;
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [parent addSubview:b];
    return b;
}

- (UIImageView *)image:(NSString *)url frame:(CGRect)f in:(UIView *)parent {
    UIImageView *v = [[UIImageView alloc] initWithFrame:f];
    v.contentMode = UIViewContentModeScaleAspectFill;
    v.clipsToBounds = YES;
    v.backgroundColor = [UIColor colorWithWhite:1 alpha:0.06];
    [parent addSubview:v];
    NSURL *u = [NSURL URLWithString:url ?: @""];
    if (u.scheme) {
        [[[NSURLSession sharedSession] dataTaskWithURL:u completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
            UIImage *img = d ? [UIImage imageWithData:d] : nil;
            dispatch_async(dispatch_get_main_queue(), ^{ if (img) v.image = img; });
        }] resume];
    }
    return v;
}

- (void)build:(NSArray *)items uid:(NSString *)uid guest:(BOOL)guest {
    for (UIView *v in self.scroll.subviews) [v removeFromSuperview];
    UIScrollView *s = self.scroll;
    CGFloat w = self.bounds.size.width, top = MAX(self.owner.view.safeAreaInsets.top, 44);

    // الغلاف المغبش من آخر مشاهدة
    if (items.count) {
        UIView *cover = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, top + 180)];
        [self image:HVStr(HVGet(items[0], @"horizontalUrl")) frame:cover.bounds in:cover];
        UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleDark]];
        blur.frame = cover.bounds;
        blur.alpha = 0.85;
        [cover addSubview:blur];
        CAGradientLayer *fade = [CAGradientLayer layer];
        fade.frame = cover.bounds;
        fade.colors = @[(id)[UIColor colorWithWhite:0 alpha:0.75].CGColor, (id)[UIColor clearColor].CGColor];
        cover.layer.mask = fade;
        [s addSubview:cover];
    }

    CGFloat y = top + 20;
    UIImageView *av = [[UIImageView alloc] initWithFrame:CGRectMake((w - 104) / 2, y, 104, 104)];
    av.image = [self avatar];
    av.contentMode = UIViewContentModeScaleAspectFill;
    av.clipsToBounds = YES;
    av.layer.cornerRadius = 52;
    av.layer.borderWidth = 3;
    av.layer.borderColor = HVAccent().CGColor;
    [s addSubview:av];
    [self button:av.frame action:@selector(pickPhoto) tag:0 in:s];
    y += 116;

    UILabel *name = [self text:[self userName] frame:CGRectMake(16, y, w - 32, 32) size:22 bold:YES in:s];
    name.textAlignment = NSTextAlignmentCenter;
    [self button:name.frame action:@selector(editName) tag:0 in:s];
    y += 34;
    UILabel *idl = [self text:guest ? @"Tap to sign in" : [uid stringByAppendingString:@"  •  Copy"]
                        frame:CGRectMake(16, y, w - 32, 22) size:13 bold:NO in:s];
    idl.textColor = [UIColor colorWithWhite:1 alpha:0.65];
    idl.textAlignment = NSTextAlignmentCenter;
    [self button:idl.frame action:guest ? @selector(signIn) : @selector(copyID) tag:0 in:s];
    y += 42;

    // الأزرار الدائرية بنفس ترتيب التطبيق
    NSArray *icons = @[@"star", @"arrow.down.circle", @"square.and.arrow.up", @"gearshape", @"square.and.pencil"];
    NSArray *titles = @[@"Favorites", @"Downloads", @"Share", @"Setting", @"Feedback"];
    CGFloat slot = (w - 16) / 5, d = MIN(60, slot - 10);
    for (NSInteger i = 0; i < 5; i++) {
        CGFloat x = 8 + slot * i + (slot - d) / 2;
        UIButton *b = [self button:CGRectMake(x, y, d, d) action:@selector(action:) tag:i in:s];
        b.backgroundColor = [UIColor colorWithWhite:1 alpha:0.10];
        b.layer.cornerRadius = d / 2;
        b.layer.borderWidth = 1;
        b.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.22].CGColor;
        b.tintColor = [UIColor whiteColor];
        UIImage *icon = [UIImage systemImageNamed:icons[i]
                                withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:22]];
        [b setImage:[icon imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate] forState:UIControlStateNormal];
        UILabel *l = [self text:titles[i] frame:CGRectMake(8 + slot * i, y + d + 6, slot, 18) size:11 bold:YES in:s];
        l.textAlignment = NSTextAlignmentCenter;
        l.adjustsFontSizeToFitWidth = YES;
    }
    y += d + 44;

    [self text:@"View history" frame:CGRectMake(20, y, w - 140, 26) size:19 bold:YES in:s];
    UIButton *more = [self button:CGRectMake(w - 100, y - 4, 80, 34) action:@selector(more) tag:0 in:s];
    [more setTitle:@"More >" forState:UIControlStateNormal];
    [more setTitleColor:[UIColor colorWithWhite:1 alpha:0.6] forState:UIControlStateNormal];
    more.titleLabel.font = [UIFont systemFontOfSize:13];
    more.contentHorizontalAlignment = UIControlContentHorizontalAlignmentRight;
    y += 38;

    if (items.count) {
        CGFloat cw = (w - 52) / 2, ch = cw * 0.58;
        UIScrollView *row = [[UIScrollView alloc] initWithFrame:CGRectMake(0, y, w, ch + 30)];
        row.showsHorizontalScrollIndicator = NO;
        NSInteger count = MIN((NSInteger)items.count, 10);
        for (NSInteger i = 0; i < count; i++) {
            id item = items[i];
            CGFloat x = 20 + i * (cw + 12);
            UIImageView *iv = [self image:HVStr(HVGet(item, @"horizontalUrl")) frame:CGRectMake(x, 0, cw, ch) in:row];
            iv.layer.cornerRadius = 12;
            double total = HVNum(HVGet(item, @"totalDuration"));
            double part = total > 0 ? MIN(1, HVNum(HVGet(item, @"progress")) / total) : 0;
            UIView *track = [[UIView alloc] initWithFrame:CGRectMake(x + 8, ch - 8, cw - 16, 3)];
            track.backgroundColor = [UIColor colorWithWhite:1 alpha:0.35];
            UIView *fill = [[UIView alloc] initWithFrame:CGRectMake(0, 0, (cw - 16) * part, 3)];
            fill.backgroundColor = HVAccent();
            [track addSubview:fill];
            [row addSubview:track];
            [self text:HVStr(HVGet(item, @"contentTitle")) frame:CGRectMake(x + 2, ch + 6, cw - 4, 20) size:13 bold:NO in:row];
            [self button:CGRectMake(x, 0, cw, ch + 26) action:@selector(openHistory:) tag:i in:row];
        }
        row.contentSize = CGSizeMake(40 + count * (cw + 12) - 12, ch + 30);
        [s addSubview:row];
        y += ch + 48;

        UIView *card = [[UIView alloc] initWithFrame:CGRectMake(16, y, w - 32, 86)];
        card.backgroundColor = [UIColor colorWithWhite:1 alpha:0.09];
        card.layer.cornerRadius = 18;
        card.layer.borderWidth = 1;
        card.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.18].CGColor;
        [s addSubview:card];
        [self text:@"Continue watching" frame:CGRectMake(18, 17, w - 140, 24) size:17 bold:YES in:card];
        UILabel *sub = [self text:HVStr(HVGet(items[0], @"contentTitle"))
                            frame:CGRectMake(18, 46, w - 140, 20) size:13 bold:NO in:card];
        sub.textColor = [UIColor colorWithWhite:1 alpha:0.65];
        UIImageView *play = [[UIImageView alloc] initWithFrame:CGRectMake(w - 32 - 66, 19, 48, 48)];
        play.backgroundColor = HVAccent();
        play.layer.cornerRadius = 24;
        play.tintColor = [UIColor whiteColor];
        play.contentMode = UIViewContentModeCenter;
        play.image = [[UIImage systemImageNamed:@"play.fill"] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
        [card addSubview:play];
        [self button:card.bounds action:@selector(openHistory:) tag:0 in:card];
        y += 86;
    } else {
        UILabel *empty = [self text:@"No history yet" frame:CGRectMake(20, y, w - 40, 40) size:14 bold:NO in:s];
        empty.textColor = [UIColor colorWithWhite:1 alpha:0.5];
        y += 40;
    }
    s.contentSize = CGSizeMake(w, y + 130);
}

// خلية التطبيق الأصلية، حتى تعمل الأزرار تمامًا كما كانت
- (id)cellWith:(NSString *)key {
    UITableView *table = HVGet(self.owner, @"tableView");
    for (UITableViewCell *cell in table.visibleCells) {
        NSString *cls = NSStringFromClass([cell class]);
        if ([cls isEqualToString:key]) return cell;
    }
    return nil;
}

- (void)action:(UIButton *)sender {
    void (^block)(NSInteger) = HVGet([self cellWith:@"KTUniversalTableViewCell"], @"universalBlock");
    if (block) block(sender.tag);
    else if ([self.owner respondsToSelector:@selector(handelUniversalActionWith:)])
        [(NSObject *)self.owner handelUniversalActionWith:sender.tag];
}

- (void)openHistory:(UIButton *)sender {
    NSArray *items = [self history];
    void (^block)(id) = HVGet([self cellWith:@"KTUniversalHistoryCell"], @"historySelectBlock");
    if (block && sender.tag < (NSInteger)items.count) block(items[sender.tag]);
    else [self more];
}

- (void)more {
    if ([self.owner respondsToSelector:@selector(toHistory)]) [(NSObject *)self.owner toHistory];
}
- (void)signIn {
    if ([self.owner respondsToSelector:@selector(clickLogin)]) [(NSObject *)self.owner clickLogin];
}
- (void)copyID {
    id header = HVGet(self.owner, @"universalView");
    if ([header respondsToSelector:@selector(uidCopy)]) [(NSObject *)header uidCopy];
}

- (void)editName {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"الاسم" message:nil
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *f) { f.text = [self userName]; }];
    __weak UIAlertController *weak = alert;
    [alert addAction:[UIAlertAction actionWithTitle:@"حفظ" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *t = weak.textFields.firstObject.text;
        if (!t.length) return;
        [[NSUserDefaults standardUserDefaults] setObject:t forKey:@"hv.profile.name"];
        [self refresh];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"إلغاء" style:UIAlertActionStyleCancel handler:nil]];
    [self.owner presentViewController:alert animated:YES completion:nil];
}

- (void)pickPhoto {
    UIImagePickerController *picker = [UIImagePickerController new];
    picker.sourceType = UIImagePickerControllerSourceTypePhotoLibrary;
    picker.allowsEditing = YES;
    picker.delegate = self;
    [self.owner presentViewController:picker animated:YES completion:nil];
}

- (void)imagePickerController:(UIImagePickerController *)picker
didFinishPickingMediaWithInfo:(NSDictionary<UIImagePickerControllerInfoKey, id> *)info {
    UIImage *img = info[UIImagePickerControllerEditedImage] ?: info[UIImagePickerControllerOriginalImage];
    NSData *data = img ? UIImageJPEGRepresentation(img, 0.9) : nil;
    [data writeToFile:HVAvatarPath() atomically:YES];
    self.signature = nil;
    [picker dismissViewControllerAnimated:YES completion:^{ [self refresh]; }];
}

@end

static void HVShowProfile(UIViewController *vc) {
    HVProfile *page = nil;
    for (UIView *v in vc.view.subviews) if ([v isKindOfClass:[HVProfile class]]) page = (HVProfile *)v;
    if (!page) {
        page = [[HVProfile alloc] initWithFrame:vc.view.bounds];
        page.owner = vc;
        [vc.view addSubview:page];
    }
    [vc.view bringSubviewToFront:page];
    [page refresh];
}

// يضيف عملًا بعد دالة موجودة دون تغيير سلوكها
static void HVAfter(Class cls, SEL sel, void (^work)(UIViewController *), BOOL hasBool) {
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    IMP original = method_getImplementation(m);
    IMP added;
    if (hasBool) {
        added = imp_implementationWithBlock(^(UIViewController *vc, BOOL flag) {
            ((void (*)(id, SEL, BOOL))original)(vc, sel, flag);
            work(vc);
        });
    } else {
        added = imp_implementationWithBlock(^(UIViewController *vc) {
            ((void (*)(id, SEL))original)(vc, sel);
            work(vc);
        });
    }
    if (!class_addMethod(cls, sel, added, method_getTypeEncoding(m))) method_setImplementation(m, added);
}

__attribute__((constructor)) static void HVProfileStart(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        Class cls = NSClassFromString(@"KTUniversalViewController");
        if (!cls) return;
        HVAfter(cls, @selector(viewWillAppear:), ^(UIViewController *vc) {
            HVShowProfile(vc);
            // السجل وبيانات الحساب قد تصل متأخرة من السيرفر
            __weak UIViewController *weak = vc;
            for (NSNumber *wait in @[@0.6, @2.0]) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait.doubleValue * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{ if (weak) HVShowProfile(weak); });
            }
        }, YES);
        HVAfter(cls, @selector(viewDidLayoutSubviews), ^(UIViewController *vc) { HVShowProfile(vc); }, NO);
    });
}
