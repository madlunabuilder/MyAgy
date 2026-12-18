import Foundation

enum LunarDateFormatter {
    static let shanghaiTimeZone: TimeZone =
        TimeZone(identifier: "Asia/Shanghai") ?? TimeZone(secondsFromGMT: 8 * 3600)!

    static let shanghaiCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = shanghaiTimeZone
        return cal
    }()

    private static let gan = Array("甲乙丙丁戊己庚辛壬癸")
    private static let zhi = Array("子丑寅卯辰巳午未申酉戌亥")
    private static let months = [
        "正月", "二月", "三月", "四月", "五月", "六月",
        "七月", "八月", "九月", "十月", "冬月", "腊月"
    ]
    private static let days = [
        "初一", "初二", "初三", "初四", "初五", "初六", "初七", "初八", "初九", "初十",
        "十一", "十二", "十三", "十四", "十五", "十六", "十七", "十八", "十九", "二十",
        "廿一", "廿二", "廿三", "廿四", "廿五", "廿六", "廿七", "廿八", "廿九", "三十"
    ]
    private static let weekdays = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]

    private static let formatterLock = NSLock()
    private static let gregorianCalendar = Calendar(identifier: .gregorian)
    private static let chineseCalendar = Calendar(identifier: .chinese)

    private static let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.calendar = Calendar(identifier: .gregorian)
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        return df
    }()

    private static let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.calendar = Calendar(identifier: .gregorian)
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "HH:mm"
        return df
    }()

    static func lunarString(for date: Date, timeZone: TimeZone = shanghaiTimeZone) -> String {
        var cal = chineseCalendar
        cal.timeZone = timeZone
        let comps = cal.dateComponents([.year, .month, .day], from: date)
        guard let year = comps.year, year >= 1,
              let month = comps.month, month >= 1, month <= months.count,
              let day = comps.day, day >= 1, day <= days.count else {
            return ""
        }
        let g = gan[(year - 1) % 10]
        let z = zhi[(year - 1) % 12]
        let leapPrefix = (comps.isLeapMonth ?? false) ? "闰" : ""
        return "\(g)\(z)年\(leapPrefix)\(months[month - 1])\(days[day - 1])"
    }

    static func parts(
        for date: Date,
        timeZone: TimeZone = shanghaiTimeZone
    ) -> (date: String, weekday: String, time: String, lunar: String) {
        formatterLock.lock()
        dateFormatter.timeZone = timeZone
        timeFormatter.timeZone = timeZone
        let dateStr = dateFormatter.string(from: date)
        let timeStr = timeFormatter.string(from: date)
        formatterLock.unlock()

        var gCal = gregorianCalendar
        gCal.timeZone = timeZone
        let wdIndex = gCal.component(.weekday, from: date) - 1
        let weekdayStr = (wdIndex >= 0 && wdIndex < weekdays.count) ? weekdays[wdIndex] : ""

        let lunarStr = lunarString(for: date, timeZone: timeZone)
        return (dateStr, weekdayStr, timeStr, lunarStr)
    }
}
