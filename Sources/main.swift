// Training Bar: a menu bar dashboard for your Strava training.
import AppKit
import Charts
import ServiceManagement
import SwiftUI

// MARK: Model

@MainActor
final class Model: ObservableObject {
    @Published var cache = Store.load()
    @Published var status = ""
    @Published var busy = false
    @Published var connected = false
    @Published var updated: Date?
    let strava = Strava()
    var demo = false

    init() { connected = strava.connected }

    var pendingPower: Int {
        cache.activities.filter { $0.isRide && $0.powerMeter && cache.curves[String($0.id)] == nil }.count
    }

    func connect(id: String, secret: String) {
        busy = true
        status = "Waiting for you to approve in the browser…"
        Task {
            do {
                try await strava.connect(clientId: id, clientSecret: secret)
                connected = true
                status = ""
                await sync()
            } catch {
                status = error.localizedDescription
            }
            busy = false
        }
    }

    func disconnect() {
        strava.disconnect()
        Store.delete()
        cache = Cache()
        connected = false
        status = ""
        updated = nil
    }

    func sync() async {
        guard connected, !demo, !busy else { return }
        busy = true
        defer { busy = false }
        status = "Updating from Strava…"
        do {
            if cache.name.isEmpty {
                let a = try await strava.athlete()
                cache.name = a.firstname ?? ""
                cache.imperial = a.measurement_preference == "feet"
            }
            // First sync: from 1 January two years ago. Later: the last 30 days again, to catch edits and deletions.
            let start = isoCal.date(from: DateComponents(year: isoCal.component(.year, from: Date()) - 2, month: 1, day: 1))!
            let latest = cache.activities.last.flatMap { parseDay($0.date) }
            let after = max(start, latest.map { addDays(-30, $0) } ?? start)
            let fresh = try await strava.activities(after: after)
            let cut = day(addDays(1, after))
            var byId = Dictionary(cache.activities.filter { $0.date < cut }.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
            for a in fresh { byId[a.id] = a }
            cache.activities = byId.values.filter { $0.date >= day(start) }.sorted { $0.start < $1.start }
            Store.save(cache)
            // Power curves need one request per ride: 40 per update keeps under Strava's 100 requests per 15 minutes.
            let todo = cache.activities.reversed().filter { $0.isRide && $0.powerMeter && cache.curves[String($0.id)] == nil }.prefix(40)
            for a in todo {
                status = "Reading power data: \(pendingPower) rides left…"
                cache.curves[String(a.id)] = bestAverages(try await strava.watts(a.id), Durations.seconds)
            }
            Store.save(cache)
            status = pendingPower > 0 ? "Power data: \(pendingPower) rides left, read in the next updates." : ""
            updated = Date()
        } catch {
            Store.save(cache)
            status = error.localizedDescription
        }
    }
}

// MARK: Style (reference palette, light and dark steps)

func dyn(_ light: UInt32, _ dark: UInt32) -> Color {
    Color(nsColor: NSColor(name: nil) { a in
        let v = a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        return NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    })
}

let blue = dyn(0x257de0, 0x338ced), orange = dyn(0xf47230, 0xe76624), aqua = dyn(0x00b894, 0x00a888)
let seriesColors = [blue, orange, aqua]

func distance(_ m: Double, _ imperial: Bool) -> String {
    imperial ? String(format: "%.0f mi", m / 1609.34) : String(format: "%.0f km", m / 1000)
}

func summary(_ a: Activity, _ imperial: Bool) -> String {
    var parts = ["\(a.name): \(hm(a.minutes))"]
    if a.meters > 500 { parts.append(distance(a.meters, imperial)) }
    if let w = a.watts { parts.append("\(Int(w)) W") }
    if let h = a.hr { parts.append("\(Int(h)) bpm") }
    return parts.joined(separator: ", ")
}

func shortDate(_ s: String) -> String { String(s.suffix(5)).replacingOccurrences(of: "-", with: "/") }

struct Section<Content: View>: View {
    let title: String
    let note: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.system(size: 11, weight: .semibold)).textCase(.uppercase).foregroundStyle(.secondary)
                Spacer()
                Text(note).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            content
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
    }
}

struct Tile: View {
    let label: String
    let value: String
    let note: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.system(size: 10)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 20, weight: .semibold, design: .rounded)).monospacedDigit()
            Text(note).font(.system(size: 10)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

func adviceIcon(_ form: Double) -> String {
    form < -30 ? "exclamationmark.triangle.fill" : form < -10 ? "arrow.up.right.circle.fill" : form < 5 ? "equal.circle.fill" : "battery.100"
}

// MARK: Sections

struct TodayView: View {
    let acts: [Activity]
    let form: Double?
    let imperial: Bool

    var body: some View {
        let today = acts.filter { $0.date == day(Date()) }
        VStack(alignment: .leading, spacing: 4) {
            Text(today.isEmpty ? "No activity today yet" : "Today")
                .font(.system(size: 15, weight: .semibold))
            ForEach(today) { a in Text(summary(a, imperial)).font(.system(size: 12)) }
            if let form {
                Label(advice(form), systemImage: adviceIcon(form)).font(.system(size: 12)).symbolRenderingMode(.hierarchical)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

func weekTitle(_ start: Date, _ back: Int) -> String {
    if back == 0 { return "This week" }
    if back == 1 { return "Last week" }
    let f = DateFormatter()
    f.dateFormat = "d MMM yyyy"
    return "Week of " + f.string(from: start)
}

struct WeekView: View {
    let acts: [Activity]
    let imperial: Bool
    @State private var back: Int
    @State private var hover: String?

    init(acts: [Activity], imperial: Bool, back: Int = 0) {
        self.acts = acts
        self.imperial = imperial
        _back = State(initialValue: back)
    }

    var body: some View {
        let start = addDays(-7 * back, mondayOf(Date()))
        let first = acts.first.flatMap { parseDay($0.date) }.map(mondayOf) ?? start
        let week = weekBars(acts, monday: start)
        let ride = week.reduce(0) { $0 + $1.ride }, other = week.reduce(0) { $0 + $1.other }
        Section(title: weekTitle(start, back), note: "ride \(hm(ride))" + (other > 0 ? " · other \(hm(other))" : "")) {
            HStack(spacing: 6) {
                Button { back += 1 } label: { Image(systemName: "chevron.left") }.disabled(start <= first).help("Previous week")
                Button { back -= 1 } label: { Image(systemName: "chevron.right") }.disabled(back == 0).help("Next week")
                if back > 0 { Button("This week") { back = 0 } }
                Spacer()
            }
            .buttonStyle(.borderless)
            Chart {
                ForEach(week) { d in
                    ForEach([("Ride", d.ride), ("Other", d.other)], id: \.0) { k, m in
                        BarMark(x: .value("Day", d.label), y: .value("Min", m), width: .ratio(0.85))
                            .foregroundStyle(by: .value("Type", k)).position(by: .value("Type", k), span: .ratio(0.9)).cornerRadius(4)
                    }
                }
                if let h = hover, let d = week.first(where: { $0.label == h }) {
                    RuleMark(x: .value("Day", h)).foregroundStyle(.clear)
                        .annotation(position: .top, overflowResolution: .init(x: .fit, y: .disabled)) { DayTip(d: d, imperial: imperial) }
                }
            }
            .chartForegroundStyleScale(["Ride": blue, "Other": aqua])
            .chartYAxis { AxisMarks(values: .stride(by: 60)) { v in AxisGridLine(); AxisValueLabel { if let m = v.as(Int.self) { Text("\(m / 60)h") } } } }
            .chartXSelection(value: $hover)
            .chartLegend(position: .bottom, alignment: .leading)
            .frame(height: 130)
            Text("Other: runs, walks, gym and the rest. Hover a day for its activities.").font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }
}

struct DayTip: View {
    let d: DayBar
    let imperial: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if d.items.isEmpty { Text("Rest day").font(.system(size: 11)) }
            ForEach(d.items) { a in Text(summary(a, imperial)).font(.system(size: 11)) }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 6).fill(.regularMaterial))
    }
}

struct Explanation: View {
    let ftp: Int
    let lthr: Int
    @State private var open = false

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            VStack(alignment: .leading, spacing: 3) {
                Text("**Load** of an activity: 1 hour at threshold (\(ftp) W, or \(lthr) bpm without power) is 100.")
                Text("**Fitness**: your average daily load over the last 42 days. It rises slowly with steady training. Higher means more trained.")
                Text("**Fatigue**: the same over the last 7 days. It jumps after a big week and drops after a few easy days.")
                Text("**Form** = fitness − fatigue. Negative means you carry fatigue: normal while you build. Positive means you are fresh.")
                Text("**Guide**: −10 to −30 is good training. Below −30 for many days risks overreaching. +5 to +15 is the right state for a test or an event. Raise fitness by no more than 5–8 a week.")
                Text("Estimated from your activities, not measured. Use it with how your legs and sleep feel. Set FTP and threshold heart rate in Settings.")
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 11)).fixedSize(horizontal: false, vertical: true).padding(.top, 2)
        } label: {
            Text("What these numbers mean").font(.system(size: 11))
        }
    }
}

struct LoadView: View {
    let load: [Load]
    let ftp: Int
    let lthr: Int
    @State private var hover: String?

    var body: some View {
        let last = load.last
        let ago = load.count > 28 ? load[load.count - 29].fitness : load.first?.fitness ?? 0
        let ramp = ((last?.fitness ?? 0) - ago) / 4
        Section(title: "Training load", note: "last 12 weeks") {
            HStack {
                Tile(label: "Fitness", value: String(format: "%.0f", last?.fitness ?? 0), note: "42-day load")
                Tile(label: "Fatigue", value: String(format: "%.0f", last?.fatigue ?? 0), note: "7-day load")
                Tile(label: "Form", value: String(format: "%+.0f", last?.form ?? 0), note: formNote(last?.form ?? 0))
            }
            Text(String(format: "Fitness %@ %.1f a week over the last 4 weeks. ", ramp >= 0 ? "up" : "down", abs(ramp)) + rampNote(ramp))
                .font(.system(size: 11)).foregroundStyle(.secondary)
            Explanation(ftp: ftp, lthr: lthr)
            Chart {
                ForEach(load) { l in
                    LineMark(x: .value("Day", l.date), y: .value("Load", l.fitness), series: .value("S", "Fitness"))
                        .foregroundStyle(by: .value("S", "Fitness")).lineStyle(StrokeStyle(lineWidth: 2))
                    LineMark(x: .value("Day", l.date), y: .value("Load", l.fatigue), series: .value("S", "Fatigue"))
                        .foregroundStyle(by: .value("S", "Fatigue")).lineStyle(StrokeStyle(lineWidth: 2))
                }
                if let h = hover, let l = load.first(where: { $0.date == h }) {
                    RuleMark(x: .value("Day", h)).foregroundStyle(Color.secondary.opacity(0.4))
                        .annotation(position: .top, overflowResolution: .init(x: .fit, y: .disabled)) { LoadTip(l: l) }
                }
            }
            .chartForegroundStyleScale(["Fitness": blue, "Fatigue": orange])
            .chartXAxis { AxisMarks(values: load.enumerated().filter { $0.offset % 28 == 14 }.map(\.element.date)) { v in AxisValueLabel { if let s = v.as(String.self) { Text(shortDate(s)) } } } }
            .chartXSelection(value: $hover)
            .chartLegend(position: .bottom, alignment: .leading)
            .frame(height: 120)
        }
    }

    func formNote(_ f: Double) -> String { f < -30 ? "very tired" : f < -10 ? "building" : f < 5 ? "balanced" : "fresh" }
}

struct LoadTip: View {
    let l: Load

    var body: some View {
        Text("\(shortDate(l.date))  fitness \(Int(l.fitness))  fatigue \(Int(l.fatigue))  form \(Int(l.form))  load \(l.stress)")
            .font(.system(size: 11)).padding(5).background(RoundedRectangle(cornerRadius: 6).fill(.regularMaterial))
    }
}

func yearsNote(_ years: [String: [Double]]) -> String {
    guard let now = years.keys.max(), let week = years[now]?.count else { return "" }
    let parts = years.keys.sorted().map { y -> String in
        let c = years[y]!
        return "'\(y.suffix(2)) \(Int(c[min(week, c.count) - 1]))h"
    }
    return "week \(week): " + parts.joined(separator: " · ")
}

struct YearsView: View {
    let years: [String: [Double]]
    @State private var hover: Int?

    var body: some View {
        let keys = years.keys.sorted()
        Section(title: "Ride hours, year on year", note: yearsNote(years)) {
            Chart {
                ForEach(keys, id: \.self) { y in
                    ForEach(Array(years[y]!.enumerated()), id: \.offset) { w, h in
                        LineMark(x: .value("Week", w + 1), y: .value("Hours", h), series: .value("Year", y))
                            .foregroundStyle(by: .value("Year", y)).lineStyle(StrokeStyle(lineWidth: 2))
                    }
                }
                if let h = hover {
                    RuleMark(x: .value("Week", h)).foregroundStyle(Color.secondary.opacity(0.4))
                        .annotation(position: .top, overflowResolution: .init(x: .fit, y: .disabled)) {
                            Text("week \(h)  " + keys.compactMap { y in years[y]!.indices.contains(h - 1) ? "\(y): \(Int(years[y]![h - 1]))h" : nil }.joined(separator: "  "))
                                .font(.system(size: 11)).padding(5).background(RoundedRectangle(cornerRadius: 6).fill(.regularMaterial))
                        }
                }
            }
            .chartForegroundStyleScale(domain: keys, range: Array(seriesColors.prefix(keys.count)))
            .chartXSelection(value: $hover)
            .chartLegend(position: .bottom, alignment: .leading)
            .frame(height: 120)
        }
    }
}

struct BestPoint: Identifiable {
    let year: String
    let duration: String
    let watts: Int
    let top: Bool
    var id: String { year + duration }
}

func bestPoints(_ rows: [String: [Int]]) -> [BestPoint] {
    let keys = rows.keys.sorted()
    var out: [BestPoint] = []
    for (i, d) in Durations.labels.enumerated() {
        let best = keys.map { rows[$0]?[i] ?? 0 }.max() ?? 0
        var labelled = false
        for k in keys {
            let w = rows[k]?[i] ?? 0
            if w == 0 { continue }  // ride never that long
            out.append(BestPoint(year: k, duration: d, watts: w, top: w == best && !labelled))
            if w == best { labelled = true }
        }
    }
    return out
}

struct BestsChart: View {
    let points: [BestPoint]
    let keys: [String]

    var body: some View {
        let lo = (points.map(\.watts).min() ?? 100) - 20, hi = (points.map(\.watts).max() ?? 300) + 25
        Chart(points) { p in
            LineMark(x: .value("Duration", p.duration), y: .value("W", p.watts), series: .value("Year", p.year))
                .foregroundStyle(by: .value("Year", p.year)).lineStyle(StrokeStyle(lineWidth: 2))
            PointMark(x: .value("Duration", p.duration), y: .value("W", p.watts))
                .foregroundStyle(by: .value("Year", p.year)).symbolSize(30)
                .annotation(position: .top, spacing: 3) {
                    if p.top { Text("\(p.watts)").font(.system(size: 10, weight: .semibold)) }
                }
        }
        .chartForegroundStyleScale(domain: keys, range: Array(seriesColors.prefix(keys.count)))
        .chartXScale(domain: Durations.labels)
        .chartYScale(domain: max(0, lo)...hi)
        .chartLegend(.hidden)
        .frame(height: 130)
    }
}

struct BestsTable: View {
    let rows: [String: [Int]]
    let keys: [String]

    var body: some View {
        Grid(alignment: .trailing, horizontalSpacing: 8, verticalSpacing: 3) {
            GridRow {
                Text("")
                ForEach(Durations.labels, id: \.self) { Text($0).foregroundStyle(.secondary) }
            }
            ForEach(Array(keys.enumerated()), id: \.offset) { i, k in
                GridRow {
                    HStack(spacing: 4) {
                        Circle().fill(seriesColors[i % 3]).frame(width: 7, height: 7)
                        Text(k)
                    }
                    .gridColumnAlignment(.leading)
                    ForEach(Array((rows[k] ?? []).enumerated()), id: \.offset) { j, w in
                        Text(w > 0 ? "\(w)" : "–").fontWeight(w > 0 && isBest(j, w) ? .bold : .regular).monospacedDigit()
                    }
                }
            }
        }
        .font(.system(size: 11))
    }

    func isBest(_ j: Int, _ w: Int) -> Bool { keys.allSatisfy { (rows[$0]?[j] ?? 0) <= w } }
}

struct BestsView: View {
    let rows: [String: [Int]]
    let pending: Int

    var body: some View {
        let keys = rows.keys.sorted()
        Section(title: "Power bests", note: "watts, best of each year") {
            if keys.isEmpty {
                Text(pending > 0 ? "Reading power data from Strava…" : "No rides with a power meter yet.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                BestsChart(points: bestPoints(rows), keys: keys)
                BestsTable(rows: rows, keys: keys)
                Text("Labels and bold: best of the years. Rides with a power meter only." + (pending > 0 ? " \(pending) rides still to read." : ""))
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: Connect and settings

struct ConnectView: View {
    @ObservedObject var model: Model
    @State private var id = ""
    @State private var secret = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Connect Strava").font(.system(size: 15, weight: .semibold))
            Text("Training Bar reads your activities from Strava. Your data stays on this Mac. Strava asks each user to make a free API app:")
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 4) {
                Text("1. Open the Strava API settings and create an app. Any name, category and website work.")
                Text("2. Set **Authorization Callback Domain** to **127.0.0.1**.")
                Text("3. Copy the Client ID and Client Secret below, then click Connect.")
            }
            .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            Button("Open Strava API settings") { NSWorkspace.shared.open(URL(string: "https://www.strava.com/settings/api")!) }
            TextField("Client ID", text: $id).textFieldStyle(.roundedBorder)
            SecureField("Client Secret", text: $secret).textFieldStyle(.roundedBorder)
            HStack {
                Button("Connect") { model.connect(id: id.trimmingCharacters(in: .whitespaces), secret: secret.trimmingCharacters(in: .whitespaces)) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.busy || secret.isEmpty || id.isEmpty || !id.trimmingCharacters(in: .whitespaces).allSatisfy(\.isNumber))
                if model.busy { ProgressView().controlSize(.small) }
            }
            if !model.status.isEmpty {
                Text(model.status).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Text("The Client Secret and the sign-in are kept in your Keychain.").font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }
}

struct NumberField: View {
    let label: String
    let unit: String
    let auto: String
    @Binding var value: Double

    var body: some View {
        let optional = Binding<Double?>(get: { value > 0 ? value : nil }, set: { value = max(0, $0 ?? 0) })
        HStack {
            Text(label).frame(width: 150, alignment: .leading)
            TextField("auto", value: optional, format: .number).textFieldStyle(.roundedBorder).frame(width: 70)
            Text(unit).foregroundStyle(.secondary)
            Spacer()
        }
        Text(auto).font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

struct SettingsView: View {
    @ObservedObject var model: Model
    let ftpAuto: Int?
    let lthrAuto: Int?
    let done: () -> Void
    @AppStorage("ftp") private var ftp = 0.0
    @AppStorage("lthr") private var lthr = 0.0
    @State private var login = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Settings").font(.system(size: 15, weight: .semibold))
            if !model.cache.name.isEmpty { Text("Connected to Strava as \(model.cache.name).").font(.system(size: 12)) }
            NumberField(label: "FTP", unit: "W", auto: "Empty: 95% of your best 20 minutes in the last 6 months" + (ftpAuto.map { " (now \($0) W)." } ?? ", or 200 W without power data."), value: $ftp)
            NumberField(label: "Threshold heart rate", unit: "bpm", auto: "Empty: 90% of your highest heart rates of the last year" + (lthrAuto.map { " (now \($0) bpm)." } ?? ", or 160 bpm without heart rate data."), value: $lthr)
            Toggle("Open at login", isOn: $login)
                .onChange(of: login) { _, on in
                    do {
                        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                    } catch {
                        login = SMAppService.mainApp.status == .enabled
                        model.status = "Open at login works only with the app in the Applications folder."
                    }
                }
            Divider()
            Button("Disconnect Strava and delete local data", role: .destructive) {
                model.disconnect()
                done()
            }
            Text("This removes the sign-in from your Keychain and the cached activities from this Mac.")
                .font(.system(size: 10)).foregroundStyle(.secondary)
        }
        .font(.system(size: 12))
    }
}

// MARK: Panel

struct Panel: View {
    @ObservedObject var model: Model
    var scroll = true
    @State private var settings = false
    @AppStorage("ftp") private var ftpSetting = 0.0
    @AppStorage("lthr") private var lthrSetting = 0.0

    var body: some View {
        let acts = model.cache.activities, today = Date()
        let ftpAuto = autoFTP(acts, model.cache.curves, today: today), lthrAuto = autoLTHR(acts, today: today)
        VStack(alignment: .leading, spacing: 10) {
            if !model.connected && !model.demo {
                ConnectView(model: model)
            } else if settings {
                SettingsView(model: model, ftpAuto: ftpAuto.map { Int($0) }, lthrAuto: lthrAuto.map { Int($0) }) { settings = false }
            } else {
                let ftp = ftpSetting > 0 ? ftpSetting : ftpAuto ?? 200
                let lthr = lthrSetting > 0 ? lthrSetting : lthrAuto ?? 160
                let dash = Dashboard(model: model, load: loadSeries(acts, today: today, ftp: ftp, lthr: lthr), ftp: Int(ftp), lthr: Int(lthr))
                if scroll { ScrollView { dash }.frame(height: 640) } else { dash }
            }
            footer
        }
        .padding(14)
        .frame(width: 460)
    }

    var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.connected && !model.status.isEmpty {
                Text(model.status).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if model.connected || model.demo {
                    Button("Refresh") { Task { await model.sync() } }.keyboardShortcut("r").disabled(model.busy)
                    Button(settings ? "Back" : "Settings") { settings.toggle() }.keyboardShortcut(",")
                }
                Spacer()
                if let u = model.updated { Text("Updated " + u.formatted(date: .omitted, time: .shortened)).font(.system(size: 10)).foregroundStyle(.secondary) }
                Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
            }
            Link("Powered by Strava", destination: URL(string: "https://www.strava.com")!).font(.system(size: 10))
        }
    }
}

struct Dashboard: View {
    @ObservedObject var model: Model
    let load: [Load]
    let ftp: Int
    let lthr: Int

    var body: some View {
        let acts = model.cache.activities, today = Date()
        VStack(alignment: .leading, spacing: 10) {
            if model.demo { Text("Demo data").font(.system(size: 11, weight: .semibold)).foregroundStyle(orange) }
            if acts.isEmpty && model.busy {
                Text("Reading your activities from Strava…").foregroundStyle(.secondary)
            }
            TodayView(acts: acts, form: load.last?.form, imperial: model.cache.imperial)
            WeekView(acts: acts, imperial: model.cache.imperial, back: model.demo ? 1 : 0)  // demo: a full week
            LoadView(load: load, ftp: ftp, lthr: lthr)
            YearsView(years: yearCurves(acts, today: today))
            BestsView(rows: yearBests(acts, model.cache.curves, today: today), pending: model.pendingPower)
        }
    }
}

// MARK: Demo data, for `--snapshot` only

func demoCache(today: Date) -> Cache {
    var c = Cache()
    var seed: UInt64 = 42
    func rnd() -> Double {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Double(seed >> 33) / Double(1 << 31)
    }
    let year = isoCal.component(.year, from: today)
    var d = isoCal.date(from: DateComponents(year: year - 2, month: 1, day: 1))!
    var id = 1
    while d <= today {
        let doy = Double(isoCal.ordinality(of: .day, in: .year, for: d)!)
        let season = 0.6 + 0.4 * sin(doy / 58)
        let fit = Double(isoCal.component(.year, from: d) - year + 2) * 8
        var mins = 0, sport = "Ride"
        switch isoCal.component(.weekday, from: d) {
        case 3, 5: mins = Int(60 + 40 * season * rnd())
        case 4: mins = 60; sport = "VirtualRide"
        case 7: mins = Int(120 + 120 * season * rnd())
        case 1: if rnd() < 0.6 { mins = Int(40 + 30 * rnd()); sport = "Run" }
        default: break
        }
        if mins > 0 && rnd() > 0.15 {
            let run = sport == "Run"
            let watts: Double? = run ? nil : 150 + fit + 30 * rnd()
            let name = run ? "Morning run" : sport == "VirtualRide" ? "Indoor intervals" : "Road ride"
            c.activities.append(Activity(id: id, name: name, sport: sport, start: day(d) + "T08:00:00", seconds: mins * 60,
                                         meters: Double(mins) * (run ? 180 : 450), climb: Double(mins) * 6,
                                         hr: 125 + 20 * rnd(), maxHr: 165 + 20 * rnd(), watts: watts, powerMeter: !run))
            if !run {
                let b = 200 + fit + 25 * rnd()
                c.curves[String(id)] = [1.6, 1.45, 1.25, 1.1, 1.0, mins >= 60 ? 0.88 : 0].map { Int(b * $0) }
            }
            id += 1
        }
        d = addDays(1, d)
    }
    return c
}

// MARK: App

@MainActor
final class Bar: NSObject, NSApplicationDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let popover = NSPopover()
    let model = Model()

    func applicationDidFinishLaunching(_ n: Notification) {
        item.button?.image = NSImage(systemSymbolName: "bicycle", accessibilityDescription: "Training Bar")
        item.button?.action = #selector(toggle)
        item.button?.target = self
        let host = NSHostingController(rootView: Panel(model: model))
        host.sizingOptions = .preferredContentSize
        popover.behavior = .transient
        popover.contentViewController = host
        Task { await model.sync() }
        Timer.scheduledTimer(withTimeInterval: 900, repeats: true) { _ in Task { await self.model.sync() } }
    }

    @objc func toggle() {
        if popover.isShown { return popover.performClose(nil) }
        if (model.updated ?? .distantPast) < Date().addingTimeInterval(-300) { Task { await model.sync() } }
        popover.show(relativeTo: item.button!.bounds, of: item.button!, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
    }
}

let args = CommandLine.arguments
if args.count > 1 && args[1] == "--selftest" {
    selfTest()
    exit(0)
}

var bar: Bar?
MainActor.assumeIsolated {
    // `--snapshot FILE.png [dark] [connect]`: renders the dashboard with demo data, or the Connect screen, to check the layout.
    if args.count > 2 && args[1] == "--snapshot" {
        let model = Model()
        if !args.contains("connect") {
            model.demo = true
            model.cache = demoCache(today: Date())
        }
        let dark = args.contains("dark")
        NSApplication.shared.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let view = Panel(model: model, scroll: false)
            .background(RoundedRectangle(cornerRadius: 12).fill(dark ? Color(white: 0.16) : Color(white: 0.97)))
            .padding(1)
            .environment(\.colorScheme, dark ? .dark : .light)
        // An offscreen window draws the real AppKit controls, which ImageRenderer leaves out.
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))  // let Charts finish its first layout
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
        exit(0)
    }
    let app = NSApplication.shared
    bar = Bar()
    app.delegate = bar
    app.setActivationPolicy(.accessory)
    app.run()
}
