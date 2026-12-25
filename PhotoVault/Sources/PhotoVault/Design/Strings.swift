import Foundation

/// Every word the app says, in one place, in Arabic.
///
/// The app is Arabic-first: it is built in Arabic, laid out right to left, and
/// there is no English screen behind it. Numbers stay in Latin digits, which is
/// what Egyptian apps and iOS itself use for counts, sizes and passcodes.
enum T {

    static let appName = "خزنة الصور"
    static let appTagline = "صورك، مقفولة على جهازك"

    // Tabs
    static let library = "المكتبة"
    static let albums = "الألبومات"
    static let search = "البحث"

    // Shared actions
    static let select = "تحديد"
    static let done = "تم"
    static let settings = "الإعدادات"
    static let delete = "حذف"
    static let cancel = "إلغاء"
    static let close = "إغلاق"
    static let restore = "استرجاع"
    static let removeAll = "حذف الكل"
    static let deleteForever = "حذف نهائي"
    static let favorite = "تفضيل"
    static let unfavorite = "إزالة من المفضّلة"
    static let saveToPhotos = "حفظ في الصور"
    static let haptics = "اهتزاز عند اللمس"
    // MARK: - Archive and recovery

    static let activityTitle = "سجل الخزنة"
    static let activityImport = "استيراد"
    static let activityExport = "تصدير أرشيف"
    static let activityRestore = "استرجاع"
    static let activityCheck = "فحص"
    static let activityLock = "قفل"
    static let activityEmpty = "لسه مفيش حاجة متسجلة."
    static let archivePreviewTitle = "اللي هيتصدّر"
    static let archiveCancel = "إلغاء التصدير"
    static func archivePreviewLine(_ count: Int, _ bytes: String) -> String { "\(itemCount(count)) · حوالي \(bytes)" }
    static let rehearsal = "جرّب الاسترجاع"
    static func rehearsalPassed(_ count: Int) -> String { "الاسترجاع اشتغل: \(count) عناصر رجعت بنفس البايتات." }
    static func rehearsalFailed(_ name: String) -> String { "الاسترجاع ما نجحش\(name.isEmpty ? "" : " على \(name)")." }
    static let resumingImport = "بيكمّل استيراد وقف"
    static let vaultCheck = "افحص الخزنة"
    static func vaultCheckClean(_ count: Int) -> String { "كل حاجة سليمة: \(count) ملف اتفتح واتأكد." }
    static func vaultCheckFound(_ ok: Int, _ bad: Int) -> String { "\(ok) سليم، و\(bad) مش مقروء. الملفات دي موجودة بس مفتاحها مش بيفتحها." }
    static let manualTitle = "الدليل"
    static let manual = "الدليل"
    static let scrubberLabel = "شريط التقدم"
    static let ofTotal = "من"
    static let replayLabel = "شغّل الفيلم تاني"
    static let videoPageLabel = "فيديو. اضغط مرة تشغّل أو توقف، ومرتين يمين أو شمال تقدّم أو ترجّع 10 ثواني."
    static let incomingRefused = "في ملفات مش اتقبلت. الملف لازم يكون صورة أو فيديو يقدر الجهاز يقراه."
    static let storageTitle = "المساحة"
    static let storageTotal = "على الديسك"
    static let storagePlain = "حجم الصور الأصلية"
    static let storageOverhead = "تكلفة التشفير"
    static let storageThumbs = "الصور المصغرة"
    static let storageIndex = "الفهرس"
    static let storageByKind = "بالنوع"
    static let storageByMonth = "بالشهر"
    static let storageLargest = "أكبر العناصر"
    static let storageOverheadNote = "التشفير بيضيف تاج 16 بايت لكل ميجا، ومفتاح صغير لكل ملف. الأرقام دي من الملفات نفسها."
    static let notEnoughSpace = "مساحة الموبايل مش كفاية للاستيراد. الخزنة بتحتاج مساحة النسخة المشفرة جنب الأصل، وبتسيب 500 ميجا لنظام التشغيل. فضّي شوية وجرّب تاني."
    static let videoFailed = "الفيلم ده مش بيتفتح على الجهاز. الملف موجود، بس مش قادر يتشغّل."
    static func archiveMismatch(_ expected: Int, _ found: Int) -> String { "الأرشيف فيه \(expected) عنصر، والمكتبة فيها \(found) بعد الاسترجاع. مفيش حاجة اتبعتت كنجاح." }
    static let archiveWrongPassword = "كلمة السر مش صح، أو الملف اتغيّر."
    static let archiveDamaged = "الملف ناقص أو فيه بايت اتغيّر. مش هتستورد جزء منه."
    static let archiveNotOurs = "ده مش ملف خزنة صور."
    static let archiveTooNew = "الملف ده اتعمل بنسخة أحدث من التطبيق. حدّث التطبيق الأول."
    static let archiveCancelled = "اتلغى التصدير، والملف اتشال."
    static let archiveWriteFailed = "مقدرتش أكتب الملف. اتأكد من المساحة وجرّب تاني."
    static let recoveryWrongCode = "الكود مش صح. راجع الحروف والمجموعات."
    static let recoveryBadCode = "الكود ناقص. لازم 24 حرف."
    static let archiveSection = "النسخة الاحتياطية"
    static let exportArchive = "تصدير أرشيف مشفّر"
    static let importArchive = "استيراد أرشيف مشفّر"
    static let archiveCaveat = "الأرشيف ملف واحد بيتقفل بكلمة سر تختارها انت. ده الشيء الوحيد اللي بيفضل بعد ما التطبيق يتشال أو الـ Apple ID يتغير، لأن مفتاح الخزنة بيموت مع التطبيق. كلمة السر دي مش محفوظة عندنا، فلو نسيتها الملف مش هيتفتح."
    static let archivePasswordTitle = "كلمة سر الأرشيف"
    static let archivePasswordHint = "8 حروف على الأقل. اكتبها في مكان تاني غير الموبايل."
    static let archivePasswordConfirm = "اكتبها تاني"
    static let archivePasswordMismatch = "الكلمتين مش زي بعض."
    static let archivePasswordTooShort = "كلمة السر قصيرة. 8 حروف على الأقل."
    static let archiveReady = "الأرشيف جاهز. احفظه في Files أو ابعتُه لنفسك."
    static let archiveNeedsOpenVault = "افتح الخزنة الأول."
    static let archiveNeedsEmptyVault = "الاستيراد بيعمل خزنة جديدة. الخزنة اللي فيها صور مش بتستورد فوقها."
    static let archiveWorkingNow = "بيشتغل…"
    static let archivePickFile = "اختار ملف .pvault"
    static func archiveImported(_ count: Int) -> String { "اترجعت \(count) حاجة من الأرشيف." }
    static let archiveRestoreTitle = "استرجاع الأرشيف"
    static let archiveRestoreHint = "الملف ده اتقفل بكلمة سر وقت التصدير. مفيش طريقة تفتحه من غيرها."

    static let recoveryTitle = "كود الاستعادة"
    static let recoveryShowOnce = "الكود ده بيظهر مرة واحدة بس، وهو الطريقة الوحيدة ترجع بيها لو نسيت الباسكود. اكتبه على ورق أو في مكان مش على الموبايل."
    static func recoveryGateTitle(_ groups: [String]) -> String { "اكتب المجموعتين " + groups.joined(separator: " و ") + " من الكود فوق" }
    static func recoveryGatePlaceholder(_ group: String) -> String { "المجموعة " + group }
    static let recoveryLater = "بعدين"
    static let recoveryLeaveConfirm = "اخرج"
    static let recoveryStay = "أكمل الكتابة"
    static let recoveryLeaveTitle = "تخرج من غير ما تكتب الكود؟"
    static let recoveryGateTitle = "اكتب المجموعتين دول للتأكيد"
    static let recoveryGateWrong = "المجموعتين مش مطابقين. بص على الكود تاني."
    static let recoveryEnterTitle = "ادخل كود الاستعادة"
    static let recoveryNewPasscode = "باسكود جديد"
    static let recoverySetUp = "الكود متسجل على الجهاز"
    static let recoveryNotSetUp = "مفيش كود استعادة متسجل"
    static let recoveryNoVault = "مفيش خزنة على الجهاز."
    static let passcodeWeak = "الباسكود ضعيف. 8 أرقام على الأقل."
    static let recoveryShowCode = "اعرض كود الاستعادة"
    static let recoveryOpen = "افتح"

    // MARK: - Protection page

    static let protectionTitle = "إزاي الخزنة بتحميك"
    static let protectionProtects = "اللي بيحميها"
    static let protectionWho = "مين يقدر يفتحها"
    static let protectionCannot = "اللي مش بيحميها منه"
    static let protectionDeleted = "لو التطبيق اتشال"
    static let protectionLineKey = "المفتاح على الجهاز"
    static let protectionLineBackup = "مستثناة من نسخ iOS"
    static let protectionLineRecovery = "كود الاستعادة"
    static let protectionLineNetwork = "مفيش شبكة في التطبيق"
    static let protectionLineIndex = "الفهرسة على الجهاز"
    static let protectionOn = "متوفر"
    static let protectionOff = "مش متوفر"
    static let protectionKeyDies = "المفتاح بيموت مع التطبيق: لو مسحت التطبيق، الصور تروح معاه. الأرشيف المشفّر هو النسخة الوحيدة اللي بتفضل."

    // MARK: - Duplicates and albums

    static let duplicatesTitle = "صور مكررة"
    static let duplicatesHint = "بنتأكد من نسخة كل صورة بعد فك تشفيرها، فالتكرار هنا يعني نفس الملف بالظبط."
    static let duplicatesScan = "دوّر على المكرر"
    static let duplicatesNone = "مفيش صور مكررة."
    static let duplicatesFound = "مجموعة مكررة"
    static let duplicateDelete = "شيل المكرر (بيتنقل للسلة)"
    static let albumSave = "احفظ البحث كألبوم"
    static let albumName = "اسم الألبوم"
    static let albumSaved = "احفظ"
    static let albumSaveMessage = "الألبوم بيتحدّث لوحده كل ما حاجة تطابق البحث ده."
    static let copied = "اتنسخ"

    // MARK: - Tour

    static let tourSkip = "تخطي"
    static let tourNext = "التالي"
    static let tourDone = "يلا بينا"
    static let backupExclusionNote = "مجلد الخزنة مستثنى من نسخ iOS الاحتياطي: اللي جوّاه مشفّر، والمفتاح مربوط بالجهاز ده، فنسخة النظام مش هتفتح على جهاز تاني. النسخة اللي بتطلع من «نسخة احتياطية مشفّرة» هي الباكب الحقيقي."
    static let captureNote = "لو الشاشة بتتسجّل أو بتتعرض على شاشة تانية، الخزنة بتتغطّى. iOS مبيسمحش لأي تطبيق يمنع تصوير الشاشة نفسه، فده حد النظام مش حد التطبيق."
    static let share = "مشاركة"
    static let shareFailed = "مقدرتش أجهّز الملف للمشاركة."
    static let ok = "تمام"
    static let errorTitle = "حصلت مشكلة"
    static let favoriteFailed = "مقدرتش أحدّث المفضلة."
    static let storageFailed = "مقدرتش أقرا أرقام الخزنة. جرّب تفتح الصفحة تاني."
    static let backupNever = "لسه معمولتش نسخة"
    static func backupOn(_ when: String) -> String { "آخر نسخة اتعملت: \(when)" }
    static let unknownError = "حاجة مش متوقعة حصلت. جرّب تاني."

    // Library
    static let emptyTitle = "الخزنة فاضية"
    static let emptyBody = "دوس + وهات صورك وفيديوهاتك. بتتشفّر قبل ما تتحفظ، وبتفضل على الجهاز ده بس. اللي بتحذفه بيروح لـ«المحذوفة» ويفضل 30 يوم."
    static let emptyAction = "إضافة صور"
    static let noResultsTitle = "مفيش نتايج"
    static let noResultsBody = "جرّب شهر أو يوم تاني، أو شيل الفلاتر."

    // Albums
    static let photos = "صور"
    static let videos = "فيديوهات"
    static let favorites = "المفضّلة"
    static let recentlyDeleted = "المحذوفة حديثًا"
    static let filteredEmptyTitle = "مفيش حاجة هنا بالفلتر ده"
    static let filteredEmptyBody = "الشبكة دي بتجمع حاجة واحدة بس (زي المفضلة أو الفيديوهات). لسه مفيش عنصر فيها، أو اللي فيها اتحذف."
    static let deletedEmptyTitle = "مفيش حاجة محذوفة"

    // Viewer
    static let couldNotOpen = "العنصر ده مش عارف يتفتح."

    // Search
    static let searchPrompt = "شهر، يوم، أو اسم ملف"
    static let searchHint = "بيبحث بالشهر أو اليوم، وباسم الملف، وبكلمة «مفضلة»."
    static let searchEmptyBody = "الخزنة لسه فاضية. روح للمكتبة ودوس + وهات صورك الأول."

    // Lock and passcode
    static let lockSubtitle = "ادخل الباسكود عشان تفتح"
    /// The biometrics button names the sensor the phone actually has, so a
    /// Touch ID phone is never asked for a Face ID it does not have.
    static func biometricsTitle(_ kind: String) -> String { "افتح بـ \(kind)" }
    static func biometricsOpening(_ kind: String) -> String { "بفتح بـ \(kind)…" }
    static func biometricsFailed(_ kind: String) -> String { "\(kind) مش قادر يفتح الخزنة، اكتب الكود." }
    static let unlockReason = "افتح خزنة الصور"
    static let wrongPasscode = "الباسكود غلط"
    static let notConfigured = "مفيش باسكود متسجّل."
    static func choosePasscode(_ digits: Int) -> String { "اختار باسكود من \(digits) أرقام" }
    static let confirmPasscode = "اكتب الباسكود تاني"
    static let setupSubtitle = "الباسكود ده هو مفتاح الخزنة. لو نسيته، الصور مش هتفتح تاني."
    static let mismatch = "الباسكودين مش زي بعض. نبدأ من الأول."
    static let passcodeRejected = "الباسكود مش مقبول. جرّب واحد تاني."
    /// Shown while a new passcode is being chosen, so a pattern like
    /// 12345678 is refused with a reason instead of a generic rejection.
    static let passcodeTooObvious = "الباسكود ده سهل أوي تخمينه. اختار أرقام مش مرتبة ومش متكررة."
    static let passcodeWeakHint = "أقوى شوية: أرقام مختلفة ومن غير ترتيب واضح."

    static func triesLeft(_ count: Int) -> String {
        switch count {
        case 1: return "فاضل محاولة واحدة"
        case 2: return "فاضل محاولتين"
        case 3...10: return "فاضل \(count) محاولات"
        default: return "فاضل \(count) محاولة"
        }
    }

    /// He was told to wait "3600 ثانية". Minutes and hours instead.
    static func waitSeconds(_ seconds: Int) -> String {
        if seconds >= 3600 {
            let hours = seconds / 3600
            let minutes = (seconds % 3600) / 60
            let head = "محاولات كتير. استنى \(span(hours, "ساعة", "ساعتين", "ساعات"))"
            return minutes > 0 ? head + " و\(span(minutes, "دقيقة", "دقيقتين", "دقايق"))" : head
        }
        if seconds >= 60 {
            return "محاولات كتير. استنى \(span(seconds / 60, "دقيقة", "دقيقتين", "دقايق"))"
        }
        return "محاولات كتير. استنى \(seconds) ثانية"
    }

    /// Two takes the dual, three to ten the plural, eleven and up the singular.
    private static func span(_ value: Int, _ one: String, _ two: String, _ few: String) -> String {
        switch value {
        case 1: return one
        case 2: return two
        case 3...10: return "\(value) \(few)"
        default: return "\(value) \(one)"
        }
    }

    // Settings
    static let security = "الأمان"
    static let changePasscode = "تغيير الباسكود"
    static let autoLock = "القفل التلقائي"
    static func biometricsSetting(_ kind: String) -> String { "فتح بـ \(kind)" }
    static let importSection = "الاستيراد"
    static let deleteOriginals = "حذف الأصل بعد الاستيراد"
    static let deleteOriginalsNote = "مقفول افتراضيًا. لما يتفتح، النسخة اللي في Photos بتتمسح بعد ما النسخة المشفّرة تكون دخلت الخزنة خلاص."
    static let storage = "التخزين"
    static let itemsLabel = "العناصر"
    static let lockNow = "اقفل دلوقتي"
    static let settingsFooter = "الصور بتتشفّر بـ AES-GCM. المفتاح في Keychain الجهاز، ونسخة مشفّرة منه جنب الصور عشان لو الـKeychain اتمسح تفضل الصور قابلة للفتح. مفيش نسخة على أي سيرفر."
    static let immediately = "فورًا"
    static let thirtySeconds = "30 ثانية"
    static let oneMinute = "دقيقة"
    static let fiveMinutes = "5 دقايق"
    static let fifteenMinutes = "15 دقيقة"
    static let currentPasscode = "الباسكود الحالي"
    static let newPasscode = "الباسكود الجديد"
    static let repeatPasscode = "اكتبه تاني"
    static let wrongCurrent = "الباسكود الحالي غلط."
    static let newMismatch = "الجديد مش زي التاني."
    static func newTooShort(_ digits: Int) -> String { "لازم \(digits) أرقام." }

    // Recently deleted
    static let deletedEmpty = "مفيش حاجة اتحذفت في آخر 30 يوم."
    static let deletedNote = "أي حاجة هنا بتتمسح لوحدها بعد 30 يوم."
    static let deleteAllTitle = "تمسح كل اللي في المحذوفة؟"
    static let lastDay = "آخر يوم"
    static let purgeNow = "امسحه خلاص"
    static let deleteAllBody = "كل اللي في المحذوفة هيتمسح من الجهاز نهائيًا، ومفيش رجوع."
    static let purgeForeverTitle = "تمسحه نهائيًا؟"
    static let purgeForeverBody = "الخطوة دي مفيهاش رجوع. الملف المشفّر هيتمسح من الجهاز على طول."
    static let openItem = "افتح"
    static let videoLabel = "فيديو"
    static let inFavorites = "في المفضلة"
    static let inDeleted = "في المحذوفة"
    static let unreadable = "مش قادر أقراها"
    static let tryAgain = "حاول تاني"
    static let exportEncrypted = "صدّر الملفات المشفرة"
    static let resetVault = "امسح الخزنة وابدأ من جديد"
    static let recordingCovers = "التسجيل شغال، فالمحتوى متغطي مؤقتًا."
    static let coveredLocked = "الخزنة مقفولة"
    static let coveredRecording = "المحتوى متغطي لأن الشاشة بتتسجل"
    static let importPhotos = "استورد صور"
    static let settingsHint = "الإعدادات"
    static let passcodeChanged = "الباسكود اتغير."
    static let backupFailed = "مقدرناش نجهّز النسخة الاحتياطية."
    static let backupReady = "النسخة جاهزة، احفظها في Files."
    static let resetFailed = "مقدرتش أمسح الخزنة. الملفات زي ما هي. جرّب تاني."
    static let preparingVideo = "بنجهّز الفيديو…"
    static let deleteThis = "احذف"
    static let deleteQuestion = "تحذف العنصر ده؟"
    static let deleteMovedNote = "هيروح لـ«المحذوفة» ويفضل قابل للرجوع 30 يوم."
    static let restoreItem = "رجّع الصورة"
    static let savedToPhotos = "اتحفظت في Photos"
    static let stopping = "بوقف…"
    static let stopImportHint = "بيوقف بعد الصورة اللي في إيده"
    static let cancelImport = "إلغاء الاستيراد"
    static let deleteDigit = "امسح رقم"
    static let checkingPasscode = "بنتحقق…"
    static let forgotPasscode = "نسيت الباسكود؟"
    static func keypadClosedHint(_ kind: String) -> String { "الكيباد اتقفل. جرّب تاني بعد شوية، أو استخدم \(kind)." }
    static let savingPasscode = "بنحفظ الباسكود…"
    static let changingPasscode = "بيتغيّر الباسكود…"
    static let changePasscodeQuestion = "تغيّر الباسكود؟"
    static let changeIt = "غيّره"
    static let newPasscodeFromNow = "الباسكود الجديد هو اللي هيفتح الخزنة من المرة الجاية."
    static let keypadLockedHint = "الكيباد مقفول شوية. استنى وبعدين جرّب."
    static let changeFailedOldWorks = "مقدرناش نغيّر الباسكود. القديم لسه شغال."
    static let versionLabel = "الإصدار"
    static let deleteOriginalsHint = "لما تشغّله، الصورة الأصلية بتتمسح من Photos بعد ما تتحفظ مشفرة."
    static let storageOnlyHere = "الصور هنا جوه التطبيق بس، ومفيش نسخة تانية منها. لو التطبيق اتشال، الصور تروح معاه."
    static let backupNote = "ده مجلد ملفات مشفّرة، ومفيش شاشة في التطبيق بتستورده. اللي بيرجّع صورك فعلاً هو أرشيف .pvault من «تصدير أرشيف مشفّر»."
    static let saveBackupToFiles = "احفظ النسخة في Files"
    static let makingBackup = "بنجهّز النسخة…"
    static let makeBackup = "انسخ مجلد الخزنة المشفّر"
    static let usedWithDeleted = "المساحة المستخدمة (مع المحذوف)"
    static let photosBytes = "صور"
    static let videosBytes = "فيديوهات"
    static func exportingProgress(_ done: Int, _ total: Int) -> String { "بيتصدّر \(done) من \(total)" }
    static func exportAllLabel(_ count: Int) -> String { "صدّر الكل لـ Photos (\(count))" }
    static let exportAllHint = "صدّر كل الصور لـ Photos"
    static let backupExclusionBanner = "الجهاز رفض يعلّم الخزنة «خارج النسخ الاحتياطي». الصور لسه مشفّرة على الجهاز، بس راجع إعدادات النسخ الاحتياطي."
    static let keyMismatchBanner = "المفتاح الموجود مش بيفتح الملفات دي، فالكتابة مقفولة عشان مفيش مفاتيح تتخلط. الصور زي ما هي."
    static let selectionDeleteNote = "هيروحوا لـ«المحذوفة» ويفضلوا قابلين للرجوع 30 يوم."
    static let addFavorite = "ضيف للمفضلة"
    static let deleteSelected = "احذف المحدد"
    static func deleteCountTitle(_ count: Int) -> String { "تحذف \(count) عنصر؟" }
    static let forgotMessage = "مفيش طريقة نرجّع الباسكود أو نفتح الصور من غيره. لو نسيته، تبدأ من جديد: الملفات المشفرة هتتنقل لمجلد اسمه Vault-abandoned ومش هتتمسح."
    static let resetVaultTitle = "مسح الخزنة والبدء من جديد"
    static let eraseWord = "امسح"
    static func typeEraseWord(_ word: String) -> String { "اكتب: \(word)" }
    static let abandonedNote = "الملفات المشفرة هتتنقل لمجلد اسمه Vault-abandoned، ومش هتتمسح. بعدها تقدر تبدأ من جديد."
    static func digitsProgress(_ count: Int, _ length: Int) -> String { "\(count) من \(length) أرقام" }

    /// Arabic counts change the noun: two takes the dual, three to ten the
    /// plural, eleven and up the singular. "فاضل 2 أيام" was on nearly every
    /// tile in Recently Deleted.
    static func daysLeft(_ days: Int) -> String {
        switch days {
        case ...1: return lastDay
        case 2: return "فاضل يومين"
        case 3...10: return "فاضل \(days) أيام"
        default: return "فاضل \(days) يوم"
        }
    }

    // Import progress
    static func importing(_ done: Int, _ total: Int) -> String {
        "بنستورد \(done) من \(total)"
    }

    // Counts, with the Arabic plural that matches the number.
    static func itemCount(_ count: Int) -> String {
        switch count {
        case 0: return "مفيش عناصر"
        case 1: return "عنصر واحد"
        case 2: return "عنصرين"
        case 3...10: return "\(count) عناصر"
        default: return "\(count) عنصر"
        }
    }

    static func selectedCount(_ count: Int) -> String {
        count == 0 ? "اختار عناصر" : "\(count) محدد"
    }

    /// One plural rule for counts, everywhere: this returned "3 عنصر".
    static func albumCount(_ count: Int) -> String { itemCount(count) }

    /// Shown for the moment between the lock screen and the first grid.
    static let opening = "بفتح الخزنة…"

    // Startup failure, shown only when the store itself cannot open.
    static let startupTitle = "الخزنة مش بتفتح"
    static let startupHint = "اقفل التطبيق وافتحه تاني. لو فضلت المشكلة، متمسحش التطبيق: صورك جوّاه."

    // MARK: Moved out of AppModel
    //
    // These were literals inside AppModel, so editing what the app says meant
    // reading Swift in the model. One home now, and the Face ID prompt is the
    // same key the lock screen uses.

    static let vaultReadFailed = "مقدرناش نقرا الباسكود المحفوظ، فالتطبيق فاضل مقفول. صورك لسه على التليفون، متقلقش."
    static let indexEmptyFilesPresent = "الفهرس فاضي والملفات موجودة، فالتطبيق وقف التنظيف بدل ما يمسح حاجة. الصور زي ما هي."
    static let vaultNewerVersion = "الخزنة دي معمولة بنسخة أحدث من التطبيق، فهي مفتوحة للقراءة بس ومفيش أي كتابة عليها."
    static let keyNotOnPhone = "الخزنة فيها ملفات، بس المفتاح اللي بيفتحها مش على التليفون. مفيش حاجة اتمسحت. جرّب تاني، ولو فضلت ابعتلي الرسالة دي."
    static let keyDoesNotMatch = "المفتاح الموجود مش بيفتح الملفات اللي في الخزنة. التطبيق قفل الكتابة عشان مايخلطش مفاتيح، والصور زي ما هي."
    static let indexLostFilesPresent = "ملف الفهرس ضاع أو اتقطع، والملفات المشفرة موجودة. مفيش حاجة اتمسحت: التطبيق وقف بدل ما يعتبرهم ملفات يتيمة."
    static let storageUnreachable = "التطبيق مش قادر يوصل للتخزين بتاعه، فالخزنة ماتفتحتش."
    static let photoAccessDenied = "مقدرناش ناخد صلاحية تعديل الصور، فحذف الأصل مقفول. لو عايزه: Settings > Photos > Photo Vault > Full Access."
    static func biometricsNeedsPasscodeFirst(_ kind: String) -> String { "افتح الخزنة بالكود الأول، وبعدها تشغّل \(kind)." }
    static func biometricsKeyStoreFailed(_ kind: String) -> String { "مقدرناش نخزّن نسخة المفتاح لـ\(kind)، فسايبينه مقفول. الكود شغال." }
    static let favoritesAddFailed = "مقدرتش أضيفهم للمفضلة."
    static let favoritesRemoveFailed = "مقدرتش أشيلهم من المفضلة."
    static let deleteFailed = "مقدرتش أحذف الصورة."
    static let deletedMoved = "اتنقلت لـ«المحذوفة». هتفضل قابلة للرجوع 30 يوم."
    static let deleteSelectionFailed = "مقدرتش أحذف العناصر المحددة."
    static let restoreFailed = "مقدرتش أرجّع الصورة."
    static let restored = "رجعت للمكتبة."
    static let purgeFailed = "مقدرتش أمسح الصورة نهائي."
    static let purged = "اتمسحت نهائيًا."
    static let purgeAllFailed = "مقدرتش أمسح كل حاجة نهائي."
    static let purgeAllDone = "المحذوفة اتفضّت."
    static let saveToPhotosFailed = "مقدرتش أحفظها في Photos."
    static let saveItemFailed = "مقدرتش أحفظ العنصر في Photos."
    static let vaultNotOpenImport = "الخزنة مش مفتوحة، فالصور ماتستوردتش."
    static let importAlreadyRunning = "في استيراد شغال. استنى يخلص أو أوقفه الأول."
    static let importStopped = "الاستيراد اتوقف. اللي دخل قبل كده اتحفظ كله."

    // Notices: the noun comes first, so a number never opens the sentence.
    static func importInterrupted(_ count: Int) -> String { "الاستيراد اتقطع قبل كده، وممكن يكون فيه \(itemCount(count)) ما دخلوش. ابدأ تاني وهنخطى اللي اتسجل." }
    static func recoveredNotice(_ count: Int) -> String { "رجعت \(itemCount(count)) من الملفات نفسها. التواريخ والأسماء اتظبطت من الملف." }
    static func orphanNotice(_ count: Int) -> String { "اتحفظوا في مجلد Orphans \(itemCount(count)) ملف مشفّر مش موجود في الفهرس، وماتمسحوش." }
    static func recordsDropped(_ count: Int) -> String { "اتشال من الفهرس \(itemCount(count)) سجل كان ملفه مش موجود." }
    static func linesSkipped(_ count: Int) -> String { "اتخطى \(count) سطر في الفهرس كان ناقص، والباقي اتحفظ." }
    static func openFailedDetail(_ detail: String) -> String { "الخزنة ماتفتحتش. جرّب تقفل التطبيق وتفتحه تاني. لو فضلت، ابعتلي الرسالة دي: \(detail)" }
    static func favoritesAdded(_ count: Int) -> String { "دخلوا \(itemCount(count)) في المفضلة." }
    static func favoritesRemoved(_ count: Int) -> String { "طلعوا \(itemCount(count)) من المفضلة." }
    static func movedToDeleted(_ count: Int) -> String { "اتنقلوا لـ«المحذوفة»: \(itemCount(count))." }
    static func importedNotice(_ count: Int) -> String { "دخلوا \(itemCount(count)) للخزنة." }
    static func importStoppedAtLock(_ count: Int) -> String { "الاستيراد اتوقف لما التطبيق اتقفل. دخلت \(count) صورة، والباقي لسه في Photos." }
    static func importFailedNotice(_ count: Int) -> String { "ماتقدروش يتستوردوا: \(itemCount(count))، والأصل بتاعهم لسه في Photos." }
    static func importMissingNotice(_ count: Int) -> String { "مش موجودين على الجهاز نفسه (غالبًا لسه في iCloud): \(itemCount(count)). افتح Photos وخليها تتحمّل، وبعدها استوردها تاني." }
    static func originalsKeptNotice(_ count: Int) -> String { "فضل في Photos \(itemCount(count)) لأن المكتبة رفضت تمسحه." }
    static func livePhotosKept(_ count: Int) -> String { "فضل في Photos عن قصد \(itemCount(count)) Live Photo: الخزنة بتحتفظ بالصورة، ومسح الأصل بياخد الفيديو معاه." }
    static func duplicatesSkipped(_ count: Int) -> String { "اتخطى \(itemCount(count)) كانوا موجودين في الخزنة قبل كده." }
    static func exportedToPhotos(_ saved: Int, _ total: Int) -> String { "اتحفظوا في Photos: \(saved) من \(total)." }

    // Protection page rows
    static let protectionLineLock = "حالة القفل دلوقتي"
    static let lockOpen = "مفتوحة"
    static let lockClosed = "مقفولة"
    static let startupLead = "التطبيق مش قادر يفتح الخزنة. صورك لسه على التليفون زي ما هي."
    static let startupDetail = "التفاصيل التقنية"
    static let photoLabel = "صورة"
    static let photoPageLabel = "الصورة في الخزنة"
    static func recoveryGateField(_ group: Int) -> String { "المجموعة \(group) من كود الاستعادة" }
}
