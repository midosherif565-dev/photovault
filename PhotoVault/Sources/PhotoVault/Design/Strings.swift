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
    static let add = "إضافة"
    static let settings = "الإعدادات"
    static let delete = "حذف"
    static let cancel = "إلغاء"
    static let save = "حفظ"
    static let close = "إغلاق"
    static let restore = "استرجاع"
    static let removeAll = "حذف الكل"
    static let deleteForever = "حذف نهائي"
    static let favorite = "تفضيل"
    static let unfavorite = "إزالة من المفضّلة"
    static let saveToPhotos = "حفظ في الصور"
    static let ok = "تمام"
    static let errorTitle = "حصلت مشكلة"
    static let unknownError = "حاجة مش متوقعة حصلت. جرّب تاني."

    // Library
    static let emptyTitle = "الخزنة فاضية"
    static let emptyBody = "دوس + وهات صورك وفيديوهاتك. بتتشفّر قبل ما تتحفظ، وبتفضل على الجهاز ده بس. اللي بتحذفه بيروح لـ«المحذوفة» ويفضل ٣٠ يوم."
    static let emptyAction = "إضافة صور"
    static let noResultsTitle = "مفيش نتايج"
    static let noResultsBody = "جرّب شهر أو يوم تاني، أو شيل الفلاتر."
    static let selectHint = "دوس على أي صورة تختارها"

    // Albums
    static let photos = "صور"
    static let videos = "فيديوهات"
    static let favorites = "المفضّلة"
    static let recentlyDeleted = "المحذوفة حديثًا"
    static let housekeeping = "الصيانة"
    static let albumsEmpty = "لسه مفيش ألبومات"
    static let albumEmptyTitle = "الألبوم فاضي"
    static let albumEmptyBody = "لسه مفيش عناصر هنا. أي حاجة تضيفها هتظهر في الألبوم ده."
    static let filteredEmptyTitle = "مفيش حاجة هنا بالفلتر ده"
    static let filteredEmptyBody = "الشبكة دي بتجمع حاجة واحدة بس (زي المفضلة أو الفيديوهات). لسه مفيش عنصر فيها، أو اللي فيها اتحذف."
    static let deletedEmptyTitle = "مفيش حاجة محذوفة"

    // Viewer
    static let couldNotOpen = "العنصر ده مش عارف يتفتح."
    static let capturedOn = "اتصورت في"
    static let vaultItem = "من الخزنة"

    // Search
    static let searchPrompt = "شهر، يوم، أو اسم ملف"
    static let searchTitle = "دوّر في الخزنة"
    static let searchHint = "بيبحث بالشهر أو اليوم، وباسم الملف، وبكلمة «مفضلة»."
    static let searchEmptyBody = "الخزنة لسه فاضية. روح للمكتبة ودوس + وهات صورك الأول."

    // Lock and passcode
    static let lockTitle = "الخزنة مقفولة"
    static let lockSubtitle = "ادخل الباسكود عشان تفتح"
    static let unlockWithFaceID = "افتح بـ Face ID"
    static let unlockReason = "افتح خزنة الصور"
    static let wrongPasscode = "الباسكود غلط"
    static let notConfigured = "مفيش باسكود متسجّل."
    static func choosePasscode(_ digits: Int) -> String { "اختار باسكود من \(digits) أرقام" }
    static let confirmPasscode = "اكتب الباسكود تاني"
    static let setupSubtitle = "الباسكود ده هو مفتاح الخزنة. لو نسيته، الصور مش هتفتح تاني."
    static let mismatch = "الباسكودين مش زي بعض. نبدأ من الأول."
    static let passcodeRejected = "الباسكود مش مقبول. جرّب واحد تاني."

    static func triesLeft(_ count: Int) -> String {
        count == 1 ? "فاضل محاولة واحدة" : "فاضل \(count) محاولات"
    }

    static func waitSeconds(_ seconds: Int) -> String {
        "محاولات كتير. استنى \(seconds) ثانية"
    }

    // Settings
    static let security = "الأمان"
    static let changePasscode = "تغيير الباسكود"
    static let autoLock = "القفل التلقائي"
    static let biometrics = "فتح بالبصمة أو الوش"
    static let importSection = "الاستيراد"
    static let deleteOriginals = "حذف الأصل بعد الاستيراد"
    static let deleteOriginalsNote = "مقفول افتراضيًا. لما يتفتح، النسخة اللي في Photos بتتمسح بعد ما النسخة المشفّرة تكون دخلت الخزنة خلاص."
    static let storage = "التخزين"
    static let itemsLabel = "العناصر"
    static let usedLabel = "المساحة المستخدمة"
    static let lockNow = "اقفل دلوقتي"
    static let settingsFooter = "الصور بتتشفّر بـ AES-GCM. المفتاح في Keychain الجهاز، ونسخة مشفّرة منه جنب الصور عشان لو الـKeychain اتمسح تفضل الصور قابلة للفتح. مفيش نسخة على أي سيرفر."
    static let immediately = "فورًا"
    static let thirtySeconds = "30 ثانية"
    static let oneMinute = "دقيقة"
    static let fiveMinutes = "5 دقايق"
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

    static func daysLeft(_ days: Int) -> String {
        days <= 1 ? lastDay : "فاضل \(days) أيام"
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

    static func albumCount(_ count: Int) -> String {
        count == 1 ? "عنصر واحد" : "\(count) عنصر"
    }

    /// Shown for the moment between the lock screen and the first grid.
    static let opening = "بفتح الخزنة…"

    // Startup failure, shown only when the store itself cannot open.
    static let startupTitle = "الخزنة مش عايفة تفتح"
    static let startupHint = "اقفل التطبيق وافتحه تاني. لو فضلت المشكلة، متمسحش التطبيق: صورك جوّاه."
}
