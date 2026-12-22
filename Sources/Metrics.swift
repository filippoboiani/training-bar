// Numbers from activities: training load, weeks, year-on-year hours, power bests. No UI here.
import Foundation

enum Durations {
    static let seconds = [60, 120, 300, 600, 1200, 3600]
    static let labels = ["1 min", "2 min", "5 min", "10 min", "20 min", "60 min"]
    static let twenty = 4  // index of 20 min
}

let isoCal: Calendar = {
    var c = Calendar(identifier: .iso8601)  // weeks start on Monday
    c.timeZone = .current
    return c
}()

let dayFormat: DateFormatter = {
    let f = DateFormatter()
    f.calendar = isoCal
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = .current
    f.dateFormat = "yyyy-MM-dd"
    return f
}()

func day(_ d: Date) -> String { dayFormat.string(from: d) }
func parseDay(_ s: String) -> Date? { dayFormat.date(from: s) }
func mondayOf(_ d: Date) -> Date { isoCal.dateInterval(of: .weekOfYear, for: d)!.start }
func addDays(_ n: Int, _ d: Date) -> Date { isoCal.date(byAdding: .day, value: n, to: d)! }
func hm(_ m: Int) -> String { "\(m / 60):" + String(format: "%02d", m % 60) }

// MARK: Power

/// One value per second. Short gaps (auto-pause, dropouts) keep the last value; longer gaps count as zero.
func resample(time: [Double], watts: [Double?]) -> [Double] {
    var out: [Double] = []
    for i in time.indices {
        let next = i + 1 < time.count ? time[i + 1] : time[i] + 1
        let gap = min(Int(next - time[i]), 3600)
        if gap <= 0 { continue }
        let w = watts[i] ?? 0
        out.append(w)
        if gap > 1 { out += Array(repeating: gap <= 5 ? w : 0, count: gap - 1) }
    }
    return out
}

/// Best average watts for each duration, from a 1 Hz power series. 0 when the ride is shorter.
func bestAverages(_ w: [Double], _ durations: [Int]) -> [Int] {
    var prefix = [0.0]
    prefix.reserveCapacity(w.count + 1)
    for x in w { prefix.append(prefix.last! + x) }
    return durations.map { d in
        guard w.count >= d else { return 0 }
        var best = 0.0
        for i in d...w.count { best = max(best, prefix[i] - prefix[i - d]) }
        return Int((best / Double(d)).rounded())
    }
}

/// Best of each year, for the last three years. Key: the year.
func yearBests(_ acts: [Activity], _ curves: [String: [Int]], today: Date) -> [String: [Int]] {
    let first = isoCal.component(.year, from: today) - 2
    var out: [String: [Int]] = [:]
    for a in acts {
        guard let c = curves[String(a.id)], c.count == Durations.seconds.count, let y = Int(a.date.prefix(4)), y >= first else { continue }
        let cur = out[String(y)] ?? Array(repeating: 0, count: c.count)
        out[String(y)] = zip(cur, c).map { max($0, $1) }
    }
    return out.filter { $0.value.contains { $0 > 0 } }
}

/// FTP estimate: 95% of the best 20 minutes in the last 180 days.
func autoFTP(_ acts: [Activity], _ curves: [String: [Int]], today: Date) -> Double? {
    let since = day(addDays(-180, today))
    let best = acts.filter { $0.date >= since }.compactMap { curves[String($0.id)]?.dropFirst(Durations.twenty).first }.max() ?? 0
    return best > 0 ? Double(best) * 0.95 : nil
}

/// Threshold heart rate estimate: 90% of the 5th highest max HR of the last year (skips strap spikes).
/// ponytail: rough rule, a lab or field test is better; the user can set it in Settings.
func autoLTHR(_ acts: [Activity], today: Date) -> Double? {
    let since = day(addDays(-365, today))
    let tops = acts.filter { $0.date >= since }.compactMap(\.maxHr).sorted(by: >)
    return tops.isEmpty ? nil : (tops[min(4, tops.count - 1)] * 0.9).rounded()
}

// MARK: Load

struct Load: Identifiable {
    let date: String
    let stress: Int
    let fitness: Double
    let fatigue: Double
    let form: Double
    var id: String { date }
}

/// Training stress of one activity: 1 hour at threshold is 100. From power on rides with a meter, else from heart rate.
func stress(_ a: Activity, ftp: Double, lthr: Double) -> Double {
    let h = Double(a.seconds) / 3600
    if a.isRide, let w = a.watts { return h * 100 * pow(w / ftp, 2) }
    if let hr = a.hr { return h * 100 * pow(hr / lthr, 2) }
    return h * 30
}

/// Fitness (42-day average load), fatigue (7-day) and form (fitness − fatigue of the day before), for the last `days` days.
func loadSeries(_ acts: [Activity], today: Date, ftp: Double, lthr: Double, days: Int = 84) -> [Load] {
    var daily: [String: Double] = [:]
    for a in acts { daily[a.date, default: 0] += stress(a, ftp: ftp, lthr: lthr) }
    guard let first = daily.keys.min().flatMap(parseDay) else { return [] }
    let end = isoCal.startOfDay(for: today), from = day(addDays(-(days - 1), end)), last = day(end)
    var ctl = 0.0, atl = 0.0, out: [Load] = []
    var d = first
    while true {
        let key = day(d)
        if key > last { break }
        let t = daily[key] ?? 0
        let form = ctl - atl
        ctl += (t - ctl) / 42
        atl += (t - atl) / 7
        if key >= from { out.append(Load(date: key, stress: Int(t.rounded()), fitness: ctl, fatigue: atl, form: form)) }
        d = addDays(1, d)
    }
    return out
}

func advice(_ form: Double) -> String {
    form < -30 ? "Very tired: take 1–2 easy days or rest before the next hard session."
        : form < -10 ? "Training zone: keep going and keep the easy days easy."
        : form < 5 ? "Balanced: a good day for a hard session."
        : "Fresh: a good day for a test, an event or a long ride. Stay fresh too long and fitness drops."
}

func rampNote(_ r: Double) -> String {
    r > 8 ? "That is fast: watch for fatigue." : r > 2 ? "A healthy build." : r > -2 ? "Steady." : "Fitness is dropping: fine in a recovery week, not for longer."
}

// MARK: Weeks and years

struct DayBar: Identifiable {
    let date: String
    let label: String
    let ride: Int
    let other: Int
    let items: [Activity]
    var id: String { date }
}

func weekBars(_ acts: [Activity], monday: Date) -> [DayBar] {
    let labels = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    return (0..<7).map { k in
        let key = day(addDays(k, monday))
        let items = acts.filter { $0.date == key }
        let ride = items.filter(\.isRide).reduce(0) { $0 + $1.minutes }
        let other = items.filter { !$0.isRide }.reduce(0) { $0 + $1.minutes }
        return DayBar(date: key, label: labels[k], ride: ride, other: other, items: items)
    }
}

/// Cumulative ride hours by week of the year, for the last three years. This year stops at the current week.
func yearCurves(_ acts: [Activity], today: Date) -> [String: [Double]] {
    let year = isoCal.component(.year, from: today)
    func week(_ d: Date) -> Int { min((isoCal.ordinality(of: .day, in: .year, for: d)! - 1) / 7, 52) }
    var weeks: [Int: [Double]] = [:]
    for a in acts where a.isRide {
        guard let y = Int(a.date.prefix(4)), y >= year - 2, let d = parseDay(a.date) else { continue }
        weeks[y, default: Array(repeating: 0, count: 53)][week(d)] += Double(a.seconds) / 3600
    }
    var out: [String: [Double]] = [:]
    for (y, ws) in weeks {
        var total = 0.0
        out[String(y)] = (0...(y == year ? week(today) : 52)).map { total += ws[$0]; return (total * 10).rounded() / 10 }
    }
    return out
}

// MARK: Self-test: `TrainingBar --selftest`

func selfTest() {
    let w = Array(repeating: 100.0, count: 600) + Array(repeating: 300.0, count: 60)
    precondition(bestAverages(w, [60, 300, 1200]) == [300, 140, 0])
    let r = resample(time: [0, 1, 2, 10], watts: [100, 100, 100, 200])
    precondition(r.count == 11 && r[2] == 100 && r[3] == 0 && r[10] == 200)
    let ride = Activity(id: 1, name: "", sport: "Ride", start: "2026-01-01T08:00:00", seconds: 3600, meters: 0, climb: 0,
                        hr: 100, maxHr: nil, watts: 250, powerMeter: true)
    precondition(Int(stress(ride, ftp: 250, lthr: 160).rounded()) == 100)
    let load = loadSeries([ride], today: parseDay("2026-01-15")!, ftp: 250, lthr: 160, days: 15)
    precondition(load.count == 15 && load[0].stress == 100 && load[1].fatigue > load[1].fitness && load[14].fatigue < load[1].fatigue)
    let week = weekBars([ride], monday: mondayOf(parseDay("2026-01-01")!))
    precondition(week[0].date == "2025-12-29" && week[3].ride == 60)
    print("self-test ok")
}
