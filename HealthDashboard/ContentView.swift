import Combine
import SwiftUI
import WidgetKit

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase

    @State private var snapshot = SharedStore.load()
    @State private var history: [DailyHealthPoint] = SharedStore.loadHistory()
    @State private var manual = SharedStore.loadManual()
    @State private var warmRoom = SharedStore.nightContextTags().contains(.warmRoom)
    // Self-report gate (S1): today's verdict and values are withheld until the morning question is answered.
    @State private var selfReports = SelfReportStore.load()
    @State private var gateWithheld = SelfReportGate.isWithheld(now: Date(), reports: SelfReportStore.load())
    @State private var revealLine: String? = nil
    @State private var showActionDialog = false

    // DXA (manual snapshots)
    @State private var dxaScans: [DXAScan] = SharedStore.loadDXAScans()
    @State private var showDXAForm = false

    // Body measurements (manual tape)
    @State private var bodyMeasurements: [BodyMeasurementEntry] = SharedStore.loadBodyMeasurements()
    @State private var showMeasurementsForm = false

    // Owns isRefreshing / errorText / the status note, and the refresh watchdog (see RefreshController).
    @State private var refresh = RefreshController(
        abandonInFlight: { HealthKitManager.shared.abandonInFlightLast28DaysFetch() }
    )
    @State private var selectedMetric: HealthMetric? = nil
        @State private var selectedBodyMetric: BodyMetric? = nil

    // MARK: - Auto refresh
    private let staleThresholdSeconds: TimeInterval = 60 * 10   // 10 min
    private let visibleRefreshIntervalSeconds: TimeInterval = 60 * 5 // 5 min

    // MARK: - Readiness
    // Stored, not computed: previously this was a computed property that called
    // ReadinessEngine.evaluate() on every access, which SwiftUI triggers on every
    // view-body re-evaluation (including each of the 5 onAppear UserDefaults loads
    // before HealthKit data even arrives). Now it's set explicitly exactly when its
    // inputs change: once from cache in onAppear, once after backfill7Days()
    // completes with full history, and once when manual inputs are edited.
    @State private var readiness: ReadinessResult = .empty

    // The weekly summary is built when its inputs change (see WeeklySummaryCache), never from the body.
    // Past days come from the verdict log and today from the live result; the engine does not run.
    @State private var weeklySummary: WeeklySummary? = nil
    @State private var weeklyCache = WeeklySummaryCache()

    private func refreshWeeklySummary() {
        // Today is scored from the live result only when it was evaluated on history ending today (not
        // from cached history ending yesterday, and not the .empty placeholder).
        let todayTruth = WeeklyVerdictInput.todayTruth(
            live: readiness, historyLastDayISO: history.last?.dayISO,
            todayISO: LiveEvaluationPolicy.todayISO())
        weeklySummary = weeklyCache.summary(
            history: history,
            verdicts: WeeklyVerdictInput(records: SharedStore.loadVerdictLog(), todayTruth: todayTruth))
    }
    
    private var readinessPresentation: ReadinessPresentation {
        readiness.presentation(manual: manual)
    }

    private var latestDXA: DXAScan? {
        dxaScans.max(by: { $0.dateISO < $1.dateISO })
    }

    private var latestMeasurements: BodyMeasurementEntry? {
        bodyMeasurements.max(by: { $0.dateISO < $1.dateISO })
    }

    private var assumedHeightIn: Double {
        latestDXA?.heightIn ?? 72.0
    }

    private func median(_ xs: [Double]) -> Double? {
        let s = xs.sorted()
        guard !s.isEmpty else { return nil }
        if s.count % 2 == 1 { return s[s.count / 2] }
        return (s[(s.count / 2) - 1] + s[s.count / 2]) / 2.0
    }

    private var wristTempDisplayDelta: Double? {
            // Use engine's 28-day baseline delta so displayed value and badge are consistent.
            readiness.tempDelta
        }

    // MARK: - Latest-value helpers (from 7-day history)
    private func latestNonNil<T>(_ keyPath: KeyPath<DailyHealthPoint, T?>) -> T? {
        history.last(where: { $0[keyPath: keyPath] != nil })?[keyPath: keyPath]
    }

    private var latestRespRate: Double? { latestNonNil(\.respiratoryRate) }

    /// 7 calendar-day slots ending at the last history day (SparklineLayout draws nil as a gap).
    private var recoverySparklines: (rhr: [Double?], hrv: [Double?], sleep: [Double?], temp: [Double?], rr: [Double?], eff: [Double?]) {
        func series(_ f: @escaping (DailyHealthPoint) -> Double?) -> [Double?] {
            DaySeries.aligned(history, days: 7, value: f)
        }
        return (
            rhr:   series { $0.restingHR },
            hrv:   series { $0.hrvMS },
            sleep: series { $0.sleepHours },
            temp:  series { $0.wristTempDeltaC },
            rr:    series { $0.respiratoryRate },
            eff:   DaySeries.aligned(dayISOs: history.map(\.dayISO), values: EfficiencySeries.perNight(history), days: 7)
        )
    }

    /// Minimum y-span for a tile sparkline: three engine first-steps (MetricBands); relative steps use the
    /// given reference, else the series median.
    private func sparkSpan(_ signal: MetricSignal, _ series: [Double?], reference: Double? = nil) -> Double? {
        MetricBands.chartSpan(signal, reference: reference ?? hdMedian(series.compactMap { $0 }))
    }

    private func sparkLabel(_ name: String, _ series: [Double?]) -> String {
        let latest = series.last(where: { $0 != nil }).flatMap { $0 }.map { String(format: $0 >= 10 ? "%.0f" : "%.1f", $0) }
        return DaySeries.accessibilityLabel(name: name, days: series.count, latest: latest)
    }
    private var latestSpO2: Double? { latestNonNil(\.spo2Pct) }
    
    private func fmtSigned1(_ v: Double?) -> String {
        guard let v else { return "--" }
        return String(format: "%+.1f", v)
    }

    private func fmt1(_ v: Double?, suffix: String = "") -> String {
        guard let v else { return "--" }
        return String(format: "%.1f%@", v, suffix)
    }

    private func fmtSleepHM(_ hours: Double?) -> String {
        guard let hours else { return "--" }
        let totalMinutes = Int((hours * 60).rounded())
        let h = totalMinutes / 60
        let m = totalMinutes % 60
        return "\(h)h \(m)m"
    }

    // MARK: - Body helpers
    private var latestBodyPoint: DailyHealthPoint? {
        history.last(where: { $0.bodyWeightLb != nil || $0.bodyFatPct != nil || $0.leanMassLb != nil })
    }

    private var fatMassLb: Double? {
        guard let w = latestBodyPoint?.bodyWeightLb,
              let bf = latestBodyPoint?.bodyFatPct
        else { return nil }
        return w * (bf / 100.0)
    }

    private var leanMass7dDelta: Double? {
        let last7 = Array(history.suffix(7))
        let leans = last7.compactMap { $0.leanMassLb }
        guard let first = leans.first, let last = leans.last else { return nil }
        return last - first
    }

    private var latestWeightDayISO: String? { history.last(where: { $0.bodyWeightLb != nil })?.dayISO }
    private var latestBodyFatDayISO: String? { history.last(where: { $0.bodyFatPct != nil })?.dayISO }
    private var latestLeanMassDayISO: String? { history.last(where: { $0.leanMassLb != nil })?.dayISO }

    private func fmtDay(_ iso: String?) -> String {
        guard let iso else { return "--" }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        guard let d = df.date(from: iso) else { return iso }
        return d.formatted(date: .abbreviated, time: .omitted)
    }

    // MARK: - Measurements deltas (keep existing behavior)
    private var waistNavelDelta4w: Double? {
        guard let latest = latestMeasurements,
              let latestWaist = latest.waistNavelIn
        else { return nil }

        let latestDate = ISODate.fromISO(latest.dateISO) ?? Date()
        let cutoff = Calendar.current.date(byAdding: .day, value: -28, to: latestDate) ?? latestDate

        let older = bodyMeasurements
            .filter { (ISODate.fromISO($0.dateISO) ?? .distantPast) <= cutoff }
            .max(by: { $0.dateISO < $1.dateISO })

        guard let baseWaist = older?.waistNavelIn else { return nil }
        return latestWaist - baseWaist
    }

    // MARK: - Trends (7 calendar days; avg/range over the 7 days before the latest day)
    private var trendSummaries: [TrendSummary] {
        let isos = history.map(\.dayISO)
        let lastISO = history.last?.dayISO

        func make(
            title: String,
            unit: String,
            systemImage: String,
            signal: MetricSignal? = nil,
            values: [Double?]
        ) -> TrendSummary {
            let w = TrendWindow.make(dayISOs: isos, values: values)
            let nowDayISO: String? = w.latestIndex.flatMap { i in
                lastISO.flatMap { DaySeries.dayISO(offset: i - 6, from: $0) }
            }
            let span = signal.flatMap { MetricBands.chartSpan($0, reference: hdMedian(w.slots.compactMap { $0 })) }
            return TrendSummary(
                title: title, unit: unit, systemImage: systemImage,
                values: w.slots, minSpan: span,
                avg: w.avg, min: w.min, max: w.max, n: w.n,
                nowValue: w.latest, nowIndex: w.latestIndex, nowDayISO: nowDayISO,
                windowCaption: DaySeries.caption(days: 7, endISO: lastISO)
            )
        }

        var out: [TrendSummary] = [
            make(title: "Resting HR", unit: "bpm", systemImage: "heart.fill",         signal: .rhr,   values: history.map { $0.restingHR }),
            make(title: "HRV",        unit: "ms",  systemImage: "waveform.path.ecg", signal: .hrv,   values: history.map { $0.hrvMS }),
            make(title: "Sleep",      unit: "h",   systemImage: "bed.double.fill",   signal: .sleep, values: history.map { $0.sleepHours })
        ]
        out[0].metric = .rhr
        out[1].metric = .hrv
        out[2].metric = .sleep

        // Absolute °C, as stored; the deviation lives on the tile and detail hero. No delta here.
        let wtVals = history.map { $0.wristTempDeltaC }
        if wtVals.contains(where: { $0 != nil }) {
            out.append(make(title: "Wrist Temp", unit: "°C", systemImage: "thermometer", signal: .wristTemp, values: wtVals))
            out[out.count - 1].metric = .wristTemp
        }

        let rrVals = history.map { $0.respiratoryRate }
        let spo2Vals = history.map { $0.spo2Pct }
        if rrVals.contains(where: { $0 != nil }) {
            out.append(make(title: "Resp Rate", unit: "br/min", systemImage: "lungs.fill", signal: .respRate, values: rrVals))
            out[out.count - 1].metric = .respRate
        }
        if spo2Vals.contains(where: { $0 != nil }) {
            out.append(make(title: "SpO2", unit: "%", systemImage: "drop.fill", signal: .spo2, values: spo2Vals))
            out[out.count - 1].metric = .spo2
        }

        func add(_ title: String, _ unit: String, _ icon: String, _ vals: [Double?]) {
            if vals.contains(where: { $0 != nil }) {
                out.append(make(title: title, unit: unit, systemImage: icon, values: vals))
            }
        }
        add("Steps", "", "figure.walk", history.map { $0.steps })
        add("Active Energy", "kcal", "flame.fill", history.map { $0.activeEnergyKcal })
        add("Exercise", "min", "figure.run", history.map { $0.exerciseMinutes })
        add("Stand", "h", "figure.stand", history.map { $0.standHours })
        add("Workouts", "", "dumbbell.fill", history.map { $0.workoutCount })
        add("Workout Time", "min", "stopwatch.fill", history.map { $0.workoutMinutes })
        add("Workout Energy", "kcal", "bolt.fill", history.map { $0.workoutEnergyKcal })

        let wVals  = history.map { $0.bodyWeightLb }
        let bfVals = history.map { $0.bodyFatPct }
        let lmVals = history.map { $0.leanMassLb }
        if wVals.contains(where: { $0 != nil }) {
            out.append(make(title: "Weight", unit: "lb", systemImage: "scalemass", values: wVals))
            out[out.count - 1].bodyMetric = .weight
        }
        if bfVals.contains(where: { $0 != nil }) {
            out.append(make(title: "Body Fat", unit: "%", systemImage: "percent", values: bfVals))
            out[out.count - 1].bodyMetric = .bodyFat
        }
        if lmVals.contains(where: { $0 != nil }) {
            out.append(make(title: "Lean Mass", unit: "lb", systemImage: "figure.strengthtraining.traditional", values: lmVals))
            out[out.count - 1].bodyMetric = .leanMass
        }

        return out
    }

    // MARK: - View
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    header

                    if gateWithheld { SelfReportPlaceholderCard() }
                    if !gateWithheld {
DashboardCard(
                        title: "Readiness",
                        trailing: AnyView(EmptyView())
                    ) {
                        VStack(alignment: .leading, spacing: 12) {

                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(readinessPresentation.headline)
                                        .font(.title2.weight(.bold))

                                    Text(readinessPresentation.subline)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                VStack(alignment: .trailing, spacing: 8) {
                                    StatusPill(title: readiness.truth.title, status: readiness.truth)

                                    Text("As of \(snapshot.updatedAt.formatted(date: .omitted, time: .shortened))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)

                                    if let note = refresh.refreshNote {
                                        Text(note)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }

                            Text(readinessPresentation.explanation)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)

                            // F-54: today's activity in words. Never changes the verdict colour; card only.
                            if let trainingLine = readinessPresentation.trainingLine {
                                Text(trainingLine)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }

                            Text(readinessPresentation.confidenceLine)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)

                            if let revealLine {
                                Text(revealLine)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }

                            if !readiness.drivers.isEmpty {
                                VStack(alignment: .leading, spacing: 8) {
                                    let displays = readiness.driverDisplays(manual: manual)
                                    ForEach(Array(displays.enumerated()), id: \.offset) { index, display in
                                        DriverRow(display: display, onTap: { selectedMetric = $0 })

                                        if index < displays.count - 1 {
                                            Divider().opacity(0.5)
                                        }
                                    }

                                    if let reconcile = readiness.reconciliationLine {
                                        Text(reconcile)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .padding(.top, 2)
                                    }
                                }
                            }

                            Button { showActionDialog = true } label: {
                                let iconName: String = {
                                    switch readiness.action {
                                    case .green: return "checkmark.circle.fill"
                                    case .yellow: return "exclamationmark.triangle.fill"
                                    case .red: return "cross.circle.fill"
                                    }
                                }()

                                HStack {
                                    Image(systemName: iconName)
                                    Text(readinessPresentation.guidanceButtonTitle)
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                }
                                .font(.subheadline.weight(.semibold))
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 2)
                            .confirmationDialog("Today’s Action", isPresented: $showActionDialog, titleVisibility: .visible) {
                                Button("OK") {}
                            } message: {
                                Text(readiness.actionMessage)
                            }

                            DisclosureGroup {
                                VStack(alignment: .leading, spacing: 12) {
                                    Text("Only use this when wearables miss the obvious.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)

                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack {
                                            Text("Pain")
                                            Spacer()
                                            Text("\(manual.painLevel)/10")
                                                .foregroundStyle(.secondary)
                                        }

                                        Slider(
                                            value: Binding(
                                                get: { Double(manual.painLevel) },
                                                set: {
                                                    manual.painLevel = Int($0.rounded())
                                                    persistManual()
                                                }
                                            ),
                                            in: 0...10,
                                            step: 1
                                        )
                                    }

                                    Toggle("Sick (systemic)", isOn: Binding(
                                        get: { manual.isSick },
                                        set: {
                                            manual.isSick = $0
                                            persistManual()
                                        }
                                    ))

                                    Text("Turn on only if you’re clearly sick (feverish, body aches, chest crud, heavy fatigue).")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)

                                    Toggle("Warm room / heat on (last night)", isOn: Binding(
                                        get: { warmRoom },
                                        set: {
                                            warmRoom = $0
                                            SharedStore.setNightContextTag(.warmRoom, on: $0)
                                        }
                                    ))
                                }
                                .padding(.top, 6)
                            } label: {
                                Label("Reality check", systemImage: "slider.horizontal.3")
                                    .font(.subheadline.weight(.semibold))
                            }
                        }
                    }
}

                    if !gateWithheld, let summary = weeklySummary {
                                            WeeklySummaryCard(summary: summary)
                                        }

                                        if !gateWithheld {
DashboardCard(
                                            title: "Recovery Signals",
                                            trailing: AnyView(
                                                Text("Latest / overnight")
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            ),
                                            collapsible: true
                                        ) {
                        let cols = [GridItem(.flexible()), GridItem(.flexible())]

                                            // Every engine-scored tile reads one MetricDisplay from history.last (the day the
                                            // engine evaluated), so value, delta, baseline label and colour cannot disagree.
                                            let todayPoint = history.last
                                            let rhrD = MetricPresentation.rhr(result: readiness, today: todayPoint)
                                            let hrvD = MetricPresentation.hrv(result: readiness, today: todayPoint)
                                            let sleepD = MetricPresentation.sleep(result: readiness, today: todayPoint)
                                            let tempD = MetricPresentation.wristTemp(result: readiness, today: todayPoint)
                                            let rrD = MetricPresentation.respRate(result: readiness, today: todayPoint)
                                            let effD = MetricPresentation.sleepEfficiency(result: readiness)

                                            LazyVGrid(columns: cols, spacing: 10) {
                                                                        MetricTile(
                                                                            title: "Resting HR",
                                                            subtitle: "Latest",
                                                            value: rhrD.valueText,
                                                            unit: rhrD.tileUnit,
                                                            systemImage: "heart.fill",
                                                            sparkValues: recoverySparklines.rhr,
                                sparkSpan: sparkSpan(.rhr, recoverySparklines.rhr),
                                sparkLabel: sparkLabel("Resting HR", recoverySparklines.rhr),
                                                            deltaText: rhrD.deltaWithUnit,
                                                            deltaSuffix: rhrD.baselineName?.suffix ?? "",
                                                            tone: rhrD.tone,
                                                            metric: .rhr,
                                                            history: history,
                                                            readiness: readiness,
                                                                            onTap: { selectedMetric = $0 }
                                                        )

                            // TEMPORARY comparison tile — sleep-window RHR is now the primary
                            // signal (see ReadinessEngine cutover); this shows Apple's raw
                            // restingHeartRate purely for reference while we keep an eye on how
                            // far the two diverge. No delta/baseline — not wired into scoring.
                            // Remove once the Apple reference is no longer needed.
                            MetricTile(
                                title: "RHR (Apple)",
                                subtitle: "For reference only",
                                value: history.last?.appleRestingHR.map { "\(Int($0.rounded())) bpm" } ?? "—",
                                unit: "",
                                systemImage: "heart.text.square"
                            )

                            MetricTile(
                                                            title: "HRV",
                                                            subtitle: "Overnight",
                                                            value: hrvD.valueText,
                                                            unit: hrvD.tileUnit,
                                                            systemImage: "waveform.path.ecg",
                                                            sparkValues: recoverySparklines.hrv,
                                sparkSpan: sparkSpan(.hrv, recoverySparklines.hrv, reference: MetricPresentation.hrv(result: readiness, today: history.last).baselineValue),
                                sparkLabel: sparkLabel("HRV", recoverySparklines.hrv),
                                                            deltaText: hrvD.deltaWithUnit,
                                                            deltaSuffix: hrvD.baselineName?.suffix ?? "",
                                                            tone: hrvD.tone,
                                                            metric: .hrv,
                                                            history: history,
                                                            readiness: readiness,
                                                            onTap: { selectedMetric = $0 }
                                                        )

                            // TEMPORARY comparison tile — sleep-window HRV is now the primary
                            // signal (see ReadinessEngine cutover); show it explicitly for the
                            // first few weeks while the 28-day baseline rebuilds from clean data.
                            // No delta/baseline — not wired into scoring. Remove once the baseline
                            // has rebuilt and this no longer adds useful context.
                            MetricTile(
                                title: "HRV (Sleep)",
                                subtitle: "Verified sleep window",
                                value: history.last?.sleepWindowHRV.map { "\(Int($0.rounded())) ms" } ?? "—",
                                unit: "",
                                systemImage: "bed.double.fill"
                            )

                            MetricTile(
                                                            title: "Sleep",
                                                            subtitle: "Asleep",
                                                            value: sleepD.valueText,
                                                            unit: "",
                                                            systemImage: "bed.double.fill",
                                                            sparkValues: recoverySparklines.sleep,
                                sparkSpan: sparkSpan(.sleep, recoverySparklines.sleep),
                                sparkLabel: sparkLabel("Sleep", recoverySparklines.sleep),
                                                            deltaText: sleepD.deltaWithUnit,
                                                            deltaSuffix: sleepD.baselineName?.suffix ?? "",
                                                            tone: sleepD.tone,
                                                            metric: .sleep,
                                                            history: history,
                                                            readiness: readiness,
                                                            onTap: { selectedMetric = $0 }
                                                        )

                            if wristTempDisplayDelta != nil {
                                MetricTile(
                                                                    title: "Wrist Temp",
                                                                    subtitle: "Overnight",
                                                                    value: tempD.valueText,
                                                                    unit: tempD.tileUnit,
                                                                    systemImage: "thermometer",
                                                                    sparkValues: recoverySparklines.temp,
                                sparkSpan: sparkSpan(.wristTemp, recoverySparklines.temp),
                                sparkLabel: sparkLabel("Wrist temperature", recoverySparklines.temp),
                                                                    deltaText: tempD.deltaWithUnit,
                                                                    deltaSuffix: tempD.baselineName?.suffix ?? "",
                                                                    tone: tempD.tone,
                                                                    metric: .wristTemp,
                                                                    history: history,
                                                                    readiness: readiness,
                                                                    onTap: { selectedMetric = $0 }
                                                                )
                            } else {
                                MetricTile(
                                    title: "Updated",
                                    subtitle: "",
                                    value: snapshot.updatedAt.formatted(date: .abbreviated, time: .shortened),
                                    unit: "",
                                    systemImage: "clock",
                                    isDateTime: true
                                )
                            }

                            if latestRespRate != nil {
                                MetricTile(
                                                                    title: "Resp Rate",
                                                                    subtitle: "Sleep avg",
                                                                    value: rrD.valueText,
                                                                    unit: rrD.tileUnit,
                                                                    systemImage: "lungs.fill",
                                                                    sparkValues: recoverySparklines.rr,
                                sparkSpan: sparkSpan(.respRate, recoverySparklines.rr),
                                sparkLabel: sparkLabel("Respiratory rate", recoverySparklines.rr),
                                                                    deltaText: rrD.deltaWithUnit,
                                                                    deltaSuffix: rrD.baselineName?.suffix ?? "",
                                                                    tone: rrD.tone,
                                                                    metric: .respRate,
                                                                    history: history,
                                                                    readiness: readiness,
                                                                    onTap: { selectedMetric = $0 }
                                                                )
                            }

                            // Sleep Quality: one tile identity at all times. The composite comes from the
                            // pipeline's attached result, restored at launch from the store (or the night's
                            // persisted composite); it never falls back to a different metric.
                            let sleepQualityTile = SleepQualityTileModel.make(
                                sleepQuality: readiness.sleepQuality,
                                lastPoint: history.last
                            )
                            MetricTile(
                                title: SleepQualityTileModel.title,
                                subtitle: sleepQualityTile.subtitle,
                                value: sleepQualityTile.value,
                                unit: sleepQualityTile.unit,
                                systemImage: "bed.double.fill",
                                sparkValues: DaySeries.aligned(history, days: 7) { $0.sleepCompositeScore },
                                sparkSpan: MetricBands.chartSpan(.sleepQuality, reference: nil),
                                sparkLabel: "Sleep quality, last 7 days",
                                metric: .sleepEff,
                                history: history,
                                readiness: readiness,
                                onTap: { selectedMetric = $0 }
                            )

                            // Sleep Efficiency: always present, from the engine (effCur/effDelta); "—" on
                            // nights the engine's guard rejects.
                            MetricTile(
                                title: "Sleep Efficiency",
                                subtitle: "Overnight",
                                value: effD.valueText,
                                unit: "",
                                systemImage: "bed.double.fill",
                                sparkValues: recoverySparklines.eff,
                                sparkSpan: sparkSpan(.sleepEfficiency, recoverySparklines.eff),
                                sparkLabel: sparkLabel("Sleep efficiency", recoverySparklines.eff),
                                deltaText: effD.deltaWithUnit,
                                deltaSuffix: effD.baselineName?.suffix ?? "",
                                tone: effD.tone,
                                metric: .sleepEfficiency,
                                history: history,
                                readiness: readiness,
                                onTap: { selectedMetric = $0 }
                            )

                            if latestSpO2 != nil {
                                MetricTile(
                                                                    title: "SpO2",
                                                                    subtitle: "Sleep avg",
                                                                    value: fmt1(latestSpO2),
                                                                    unit: "%",
                                                                    systemImage: "drop.fill",
                                                                    metric: .spo2,
                                                                    history: history,
                                                                    readiness: readiness,
                                                                    onTap: { selectedMetric = $0 }
                                                                )
                            }
                        }
                    }
}

                    if !gateWithheld {
DashboardCard(
                        title: "Load Signals",
                        trailing: AnyView(
                            Button { Task { await backfill7Days(source: .userTap) } } label: {
                                Label("Refresh", systemImage: "arrow.clockwise")
                                    .font(.subheadline.weight(.semibold))
                            }
                                .disabled(refresh.isRefreshing)
                                                        ),
                                                        collapsible: true
                                                    ) {
                                                        let cols = [GridItem(.flexible()), GridItem(.flexible())]

                        LazyVGrid(columns: cols, spacing: 10) {
                            MetricTile(title: "Steps", subtitle: "Today so far", value: "\(snapshot.stepsToday)", unit: "", systemImage: "figure.walk")
                            MetricTile(title: "Active Energy", subtitle: "Today so far", value: "\(snapshot.activeEnergyTodayKcal)", unit: "kcal", systemImage: "flame.fill")
                            MetricTile(title: "Exercise", subtitle: "Today so far", value: "\(snapshot.exerciseMinutesToday)", unit: "min", systemImage: "figure.run")
                            MetricTile(title: "Stand", subtitle: "Today so far", value: String(format: "%.1f", snapshot.standHoursToday), unit: "h", systemImage: "figure.stand")

                            if snapshot.workoutCountToday > 0 {
                                                            MetricTile(title: "Workouts", subtitle: "Today", value: "\(snapshot.workoutCountToday)", unit: "", systemImage: "dumbbell.fill")
                                                        }

                                                        // Loads have no engine baseline (Phase 8): value only, neutral, no delta. The
                                                        // current day is partial, so it is labelled and never compared.
                                                        let trimpD = MetricPresentation.trainingLoad(today: history.last)
                                                        let strengthD = MetricPresentation.strengthLoad(today: history.last)
                                                        MetricTile(
                                                            title: "Training Load",
                                                            subtitle: DayCompleteness.subtitle("TRIMP score", dayISO: history.last?.dayISO),
                                                            value: trimpD.valueText,
                                                            unit: "",
                                                            systemImage: "bolt.heart.fill",
                                                            metric: .trainingLoad,
                                                            onTap: { selectedMetric = $0 }
                                                        )
                            MetricTile(
                                title: "Strength Load",
                                subtitle: DayCompleteness.subtitle("Volume score", dayISO: history.last?.dayISO),
                                value: strengthD.valueText,
                                unit: "",
                                systemImage: "dumbbell.fill",
                                metric: .strengthLoad,
                                onTap: { selectedMetric = $0 }
                            )
                        }

                        if let errorText = refresh.errorText {
                            Text(errorText)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .padding(.top, 6)
                        }
                    }
}

                    DashboardCard(
                                            title: "Body",
                                            trailing: AnyView(Text("Smart scale → Apple Health").font(.caption).foregroundStyle(.secondary)),
                                            collapsible: true
                                        ) {
                                            VStack(alignment: .leading, spacing: 10) {
                                                BodyRow(
                                                    title: "Weight",
                                                    value: latestBodyPoint?.bodyWeightLb.map { String(format: "%.1f lb", $0) } ?? "--",
                                                    footnote: "Last weigh-in",
                                                    footnoteValue: fmtDay(latestWeightDayISO),
                                                    onTap: { selectedBodyMetric = .weight }
                                                )
                                                Divider().opacity(0.6)

                                                BodyRow(
                                                    title: "Body Fat",
                                                    value: latestBodyPoint?.bodyFatPct.map { String(format: "%.1f%%", $0) } ?? "--",
                                                    footnote: "Last body fat",
                                                    footnoteValue: fmtDay(latestBodyFatDayISO),
                                                    onTap: { selectedBodyMetric = .bodyFat }
                                                )
                                                Divider().opacity(0.6)

                                                BodyRow(
                                                    title: "Lean Mass",
                                                    value: latestBodyPoint?.leanMassLb.map { String(format: "%.1f lb", $0) } ?? "--",
                                                    footnote: "Last lean mass",
                                                    footnoteValue: fmtDay(latestLeanMassDayISO),
                                                    onTap: { selectedBodyMetric = .leanMass }
                                                )
                            Divider().opacity(0.6)

                            BodyRow(
                                title: "Fat Mass",
                                value: fatMassLb.map { String(format: "%.1f lb", $0) } ?? "--",
                                footnote: "Derived (Weight × BF%)",
                                footnoteValue: ""
                            )
                            Divider().opacity(0.6)

                            BodyRow(
                                title: "Lean Mass (7d Δ)",
                                value: leanMass7dDelta.map { String(format: "%+.1f lb", $0) } ?? "--",
                                footnote: "Last 7 points",
                                footnoteValue: ""
                            )
                        }
                    }

                    DashboardCard(
                        title: "Measurements",
                        trailing: AnyView(
                            HStack(spacing: 12) {
                                Button { showMeasurementsForm = true } label: {
                                    Label("Add", systemImage: "plus")
                                        .font(.subheadline.weight(.semibold))
                                }

                                NavigationLink {
                                    BodyMeasurementsHistoryView(entries: $bodyMeasurements)
                                } label: {
                                    Label("History", systemImage: "list.bullet")
                                        .font(.subheadline.weight(.semibold))
                                }
                            }
                                                    ),
                                                    collapsible: true
                                                ) {
                                                    if let e = latestMeasurements {
                            BodyMeasurementsSummaryView(entry: e, heightIn: assumedHeightIn, deltaWaist4w: waistNavelDelta4w)
                        } else {
                            ContentUnavailableView(
                                "No measurements yet",
                                systemImage: "ruler",
                                description: Text("Add waist measurements to track body comp trends between DXA scans.")
                            )
                        }
                    }

                    DashboardCard(
                        title: "DXA",
                        trailing: AnyView(
                            HStack(spacing: 12) {
                                Button { showDXAForm = true } label: {
                                    Label("Add", systemImage: "plus")
                                        .font(.subheadline.weight(.semibold))
                                }

                                NavigationLink {
                                    DXAHistoryView(scans: $dxaScans)
                                } label: {
                                    Label("History", systemImage: "list.bullet")
                                        .font(.subheadline.weight(.semibold))
                                }
                            }
                                                    ),
                                                    collapsible: true
                                                ) {
                                                    if let s = latestDXA {
                            DXASummaryView(scan: s)
                        } else {
                            ContentUnavailableView(
                                "No DXA scans yet",
                                systemImage: "doc.text.magnifyingglass",
                                description: Text("Tap Add to enter your scan values. DXA stays separate from daily readiness, but powers body-comp trends.")
                            )
                        }
                    }

                    if !gateWithheld {
DashboardCard(
                        title: "Trends",
                        trailing: AnyView(
                            Button { Task { await backfill7Days(source: .userTap) } } label: {
                                Label("Refresh", systemImage: "chart.line.uptrend.xyaxis")
                                    .font(.subheadline.weight(.semibold))
                            }
                                .disabled(refresh.isRefreshing)
                                                        ),
                                                        collapsible: true
                                                    ) {
                                                        VStack(alignment: .leading, spacing: 10) {
                                                            Text("Latest value · average and range over the 7 days before it (n shown)")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                                                            ForEach(trendSummaries) { s in
                                                                                            HDTrendRow(
                                                                                                summary: s,
                                                                                                onTap: { selectedMetric = $0 },
                                                                                                onBodyTap: { selectedBodyMetric = $0 }
                                                                                            )
                                                                                        }
                        }
                    }
}
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 20)
            }
            .background(Color(.systemGroupedBackground))
                        .navigationTitle("Health Dashboard")
                        .navigationDestination(item: $selectedMetric) { metric in
                                        MetricDetailView(metric: metric, history: history, readiness: readiness)
                                    }
                                    .navigationDestination(item: $selectedBodyMetric) { metric in
                                        BodyMetricDetailView(metric: metric, history: history, dxaScans: dxaScans)
                                    }
            .navigationBarTitleDisplayMode(.large)
            .onAppear {
                snapshot = SharedStore.load()
                history = SharedStore.loadHistory()
                manual = SharedStore.loadManual()
                warmRoom = SharedStore.nightContextTags().contains(.warmRoom)
                dxaScans = SharedStore.loadDXAScans()
                bodyMeasurements = SharedStore.loadBodyMeasurements()
                // One explicit evaluation from cached history — holds until the
                // post-fetch assignment in backfill7Days() replaces it. Cached history can still
                // end yesterday on the first open of a day; that evaluation is shown but not persisted.
                readiness = LiveEvaluationPolicy.restoringSleepQuality(
                    LiveEvaluationPolicy.evaluateForLive(history: history, manual: manual),
                    history: history
                )
                refreshWeeklySummary()
                refreshSelfReport()
            }
            .onChange(of: history) { _, _ in refreshWeeklySummary(); refreshSelfReport() }
            .onChange(of: readiness.truth) { _, _ in refreshWeeklySummary(); refreshSelfReport() }   // today's live verdict
            .sheet(isPresented: .constant(gateWithheld)) {
                SelfRatingSheet(onSelect: submitMorning)
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in refreshSelfReport() }
            .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { _ in refreshSelfReport() }   // the 04:00 gate start
            .sheet(isPresented: $showDXAForm) {
                DXAFormView(initial: nil) { scan in
                    SharedStore.upsertDXAScan(scan)
                    dxaScans = SharedStore.loadDXAScans()
                }
            }
            .sheet(isPresented: $showMeasurementsForm) {
                BodyMeasurementsFormView(initial: nil) { entry in
                    SharedStore.upsertBodyMeasurement(entry)
                    bodyMeasurements = SharedStore.loadBodyMeasurements()
                }
            }
            .onChange(of: scenePhase) { _, newPhase in
                guard newPhase == .active else { return }
                warmRoom = SharedStore.nightContextTags().contains(.warmRoom)
                refreshWeeklySummary()   // a new calendar day changes the week window
                refreshSelfReport()
                Task { await refreshIfStale(maxAgeSeconds: staleThresholdSeconds, source: .foreground) }
            }
            .task {
                await refreshIfStale(maxAgeSeconds: staleThresholdSeconds, source: .foreground)
            }
            .task {
                await visibleAutoRefreshLoop()
            }
        }
    }

    // MARK: - Self-report gate (S1)

    /// Re-reads the store and recomputes the gate and the reveal line. Only assigns when something changed,
    /// so the per-minute tick does not re-render the dashboard.
    private func refreshSelfReport() {
        let reports = SelfReportStore.load()
        if reports != selfReports { selfReports = reports }
        let withheld = SelfReportGate.isWithheld(now: Date(), reports: reports)
        if withheld != gateWithheld { gateWithheld = withheld }
        let today = SelfReportGate.dayISO(Date())
        // The verdict captured at reveal (SelfReportStore.captureReveal), not the latest record: the line
        // does not change when the day's verdict is rewritten later.
        let line = SelfReportReveal.line(report: reports[today], current: readiness.truth)
        if line != revealLine { revealLine = line }
    }

    private func submitMorning(_ m: MorningReadiness) {
        let stored = SelfReportStore.setMorning(m)
        if stored { RefreshPipeline.shared.republishSelfReport() }   // captures the verdict if today's is already in
        refreshSelfReport()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Consolidated recovery + body metrics")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Persistence
    private func persistManual() {
        SharedStore.saveManual(manual)

        var snap = SharedStore.load()
        snap.updatedAt = Date()
        SharedStore.save(snap)
        snapshot = snap

        // Manual inputs (pain/sick) feed the engine directly — re-evaluate once,
        // explicitly, since readiness is no longer recomputed on every render.
        // Preserve the last-computed sleep composite: manual edits don't change sleep,
        // and segments aren't re-fetched here, so carry it over rather than dropping to nil.
        var reeval = LiveEvaluationPolicy.evaluateForManualEdit(history: history, manual: manual)
        reeval.sleepQuality = readiness.sleepQuality
        readiness = reeval

        SharedStore.saveWidgetProjection(WidgetProjection.make(
            readiness: readiness, snapshot: snapshot, history: history,
            divergenceReason: DivergenceReason.make(result: readiness, manual: manual),
            todayRevealed: SelfReportGate.todayRevealedState(now: Date(), reports: SelfReportStore.load())))

        WidgetCenter.shared.reloadTimelines(ofKind: "HealthDashboardWidget")
    }

    private func backfill7Days(source: RefreshSource) async {
        // RefreshController owns the isRefreshing guard, the 45 s watchdog and the orphan guard: a fetch
        // that finishes after a timeout never reaches the pipeline below. The post-fetch steps themselves
        // live in RefreshPipeline, shared with the background observer; a refresh that joined a fetch
        // another caller already ingested adopts that result instead of re-running anything.
        let probe = RefreshProbe()
        let outcome = await refresh.run(
            source: source,
            probe: probe,
            fetch: {
                try await HealthKitManager.shared.requestAuthorization()
                let fetched = try await HealthKitManager.shared.fetchLast28DaysWithGeneration(
                    didJoinExisting: { probe.joined = $0 }
                )
                probe.generation = fetched.generation

                #if DEBUG
                if let lastDay = fetched.points.last?.dayISO {
                    try? await HealthKitManager.shared.debugDumpSleepSamplesForDay(lastDay)
                }
                #endif
                return fetched.points
            },
            apply: { points in
                _ = SharedStore.checkAppGroupAccess(tag: "backfill7Days() pre-save")
                switch RefreshPipeline.shared.ingest(points: points, generation: probe.generation, source: source) {
                case .ran(let result), .alreadyIngested(let result):
                    adopt(result)
                case .emptyPoints:
                    break
                }
            }
        )
        guard outcome == .applied else {
            #if DEBUG
            RefreshDurationLog.dumpRefreshDurations()   // timeouts and failures are the interesting runs
            #endif
            return
        }

        // Was previously dumped twice (once here, once before reloadTimelines) —
        // each debugDump() call re-reads snapshot/history/manual from UserDefaults
        // purely for logging, doubling the "load() called N times per launch" count.
        SharedStore.debugDump(tag: "AFTER Backfill 7 Days")
        SharedStore.dumpVerdictLog()
        #if DEBUG
        SharedStore.dumpSelfReportLog()
        SharedStore.dumpShadowVerdictLog()
        SharedStore.dumpVerdictWriteHistory()
        QueryTiming.dump()
        RefreshDurationLog.dumpRefreshDurations()
        SharedStore.dumpSubThresholdYellows()
        SpO2Last28.dump(history)   // S3 C diagnostic: what the SpO2 bands say about the last 28 days
        if !R1Replay.hasRun {   // once per launch, after the first applied refresh
            R1Replay.hasRun = true
            SharedStore.dumpR1Replay()
        }
        #endif
    }

    /// Takes a pipeline result into view state.
    private func adopt(_ result: RefreshPipeline.Result) {
        history = result.points
        snapshot = result.snapshot
        readiness = result.readiness
    }

    // MARK: - Auto refresh helpers
    private func refreshIfStale(maxAgeSeconds: TimeInterval, source: RefreshSource) async {
        // The launch, foreground and auto-loop refreshes all come through here. As an XCTest host the app
        // must not start its own HealthKit fetch (see AppEnvironment). A user tap does not come through here.
        guard !AppEnvironment.isRunningTests else { return }
        // A HealthKit background launch builds this view too; its launch .task must not start a
        // foreground-source fetch that then runs unattended. The scenePhase handler covers the real
        // transition to active.
        guard RefreshGate.mayStart(source: source, appState: AppStateSnapshot.current().appState) else { return }
        guard !refresh.isRefreshing else { return }

        let previousUpdatedAt = snapshot.updatedAt

        await MainActor.run {
            snapshot = SharedStore.load()
            history = SharedStore.loadHistory()
            manual = SharedStore.loadManual()

            // A background delivery (hkObserver) can save newer data while this view is on screen;
            // nothing else re-evaluates `readiness`, so the card would keep the older result.
            // Display-only: the delivery already persisted its own verdict.
            if LiveEvaluationPolicy.needsReevaluation(previousUpdatedAt: previousUpdatedAt,
                                                      currentUpdatedAt: snapshot.updatedAt) {
                var refreshed = LiveEvaluationPolicy.evaluateForDisplay(history: history, manual: manual)
                refreshed.sleepQuality = readiness.sleepQuality   // not computed by the engine; keep the last composite
                readiness = refreshed
            }
        }

        let age = Date().timeIntervalSince(snapshot.updatedAt)
        guard age > maxAgeSeconds else { return }

        await backfill7Days(source: source)
    }

    private func visibleAutoRefreshLoop() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: UInt64(visibleRefreshIntervalSeconds * 1_000_000_000))
            await refreshIfStale(maxAgeSeconds: staleThresholdSeconds, source: .autoLoop)
        }
    }
}
// MARK: - Trend models + row (Sparkline is in Shared/TrendUI.swift)

fileprivate struct TrendSummary: Identifiable {
    let id = UUID()

    let title: String
    let unit: String
    let systemImage: String
    let values: [Double?]           // 7 calendar-day slots ending at the latest history day
    let minSpan: Double?
    var metric: HealthMetric? = nil
    var bodyMetric: BodyMetric? = nil

    // Over the 7 days before the latest day: the latest day may be partial and is never compared.
    let avg: Double?
    let min: Double?
    let max: Double?
    let n: Int

    let nowValue: Double?
    let nowIndex: Int?
    let nowDayISO: String?
    let windowCaption: String
}

fileprivate func fmt(_ v: Double?, digits: Int, unit: String) -> String {
    guard let v else { return "--" }
    return String(format: "%.\(digits)f", v) + (unit.isEmpty ? "" : " \(unit)")
}

fileprivate func fmtSigned(_ v: Double?, digits: Int, unit: String) -> String {
    guard let v else { return "Δ --" }
    return "Δ " + String(format: "%+.\(digits)f", v) + (unit.isEmpty ? "" : " \(unit)")
}

fileprivate func fmtSignedPlain(_ v: Double?, digits: Int, unit: String) -> String {
    guard let v else { return "--" }

    let formatted = String(format: "%+.\(digits)f", v)
    return formatted + (unit.isEmpty ? "" : " \(unit)")
}

fileprivate struct HDTrendRow: View {
    let summary: TrendSummary
    var onTap: ((HealthMetric) -> Void)? = nil
    var onBodyTap: ((BodyMetric) -> Void)? = nil

    /// The latest point is the current wall-clock day, so a daily total is still accumulating.
    private var isLatestPointToday: Bool {
        summary.nowIndex == summary.values.count - 1
            && !DayCompleteness.isComplete(dayISO: summary.nowDayISO)
    }

    private var nowLabel: String {
        switch summary.title {
        case "Steps", "Active Energy", "Exercise", "Stand", "Workouts", "Workout Time", "Workout Energy":
            return isLatestPointToday ? "Today so far" : "Latest day"

        case "HRV", "Sleep", "Wrist Temp", "Resp Rate", "SpO2":
            return "Latest overnight"

        case "Weight":
            return "Latest weigh-in"

        case "Body Fat", "Lean Mass":
            return "Latest reading"

        case "Resting HR":
            return "Latest"

        default:
            return "Latest"
        }
    }

    private var digits: Int {
        switch summary.title {
        case "Steps", "Active Energy", "Exercise", "Stand", "Workouts", "Workout Time", "Workout Energy":
            return 0
        case "Resting HR", "HRV":
            return 0
        case "Wrist Temp":
            return 2
        default:
            return 1
        }
    }
    
    fileprivate func fmtTrendValue(_ v: Double?, digits: Int, unit: String, title: String) -> String {
        guard let v else { return "--" }

        if title == "Steps" {
            let nf = NumberFormatter()
            nf.numberStyle = .decimal
            nf.maximumFractionDigits = 0
            return nf.string(from: NSNumber(value: v)) ?? "\(Int(v.rounded()))"
        }

        let value = String(format: "%.\(digits)f", v)
        return value + (unit.isEmpty ? "" : " \(unit)")
    }

    private func fmtDay(_ iso: String?) -> String {
        guard let iso else { return "--" }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        guard let d = df.date(from: iso) else { return iso }
        return d.formatted(date: .abbreviated, time: .omitted)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: summary.systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                Text(summary.title)
                    .font(.subheadline.weight(.semibold))

                Spacer()

                HDTrendSparkline(
                    values: summary.values,
                    minSpan: summary.minSpan,
                    accessibilityLabel: DaySeries.accessibilityLabel(
                        name: summary.title, days: summary.values.count,
                        latest: summary.nowValue.map { fmtTrendValue($0, digits: digits, unit: summary.unit, title: summary.title) })
                )
                    .frame(width: 72, height: 28)
                    .opacity(0.85)
            }

            Text(summary.windowCaption)
                .font(.caption2)
                .foregroundStyle(.secondary)

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(nowLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text(fmtTrendValue(summary.nowValue, digits: digits, unit: summary.unit, title: summary.title))
                    .font(.title3.weight(.bold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                Spacer()

                if let idx = summary.nowIndex, idx != summary.values.count - 1 {
                    Text("As of \(fmtDay(summary.nowDayISO))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                }
            }

            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Prior 7d avg")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    Text(fmtTrendValue(summary.avg, digits: digits, unit: summary.unit, title: summary.title))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()

                    Text("n=\(summary.n) of 7")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if let lo = summary.min, let hi = summary.max {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Prior 7d range")
                            .font(.caption2)
                            .foregroundStyle(.secondary)

                        Text("\(fmtTrendValue(lo, digits: digits, unit: "", title: summary.title))–\(fmtTrendValue(hi, digits: digits, unit: summary.unit, title: summary.title))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                }

                Spacer(minLength: 0)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(.systemBackground))
        )
        .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color.black.opacity(0.06), lineWidth: 1)
                )
                .overlay(alignment: .trailing) {
                    if summary.metric != nil {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary.opacity(0.5))
                            .padding(.trailing, 14)
                    }
                }
                .onTapGesture {
                    if let m = summary.metric { onTap?(m) }
                }
            }
        }

// MARK: - Components (local)

fileprivate struct MetricTile: View {
    let title: String
    var subtitle: String = ""
    let value: String
    let unit: String
    let systemImage: String
    var isDateTime: Bool = false
    var sparkValues: [Double?]? = nil
    var sparkSpan: Double? = nil
    var sparkLabel: String? = nil
    var deltaText: String? = nil        // preformatted by MetricPresentation ("+1.9 bpm")
    var deltaSuffix: String = ""        // the baseline name ("vs 28d median")
    var tone: MetricTone = .neutral     // from the engine's scoring bands
    var metric: HealthMetric? = nil
    var history: [DailyHealthPoint] = []
    var readiness: ReadinessResult? = nil

    var onTap: ((HealthMetric) -> Void)? = nil

        var body: some View {
            Group {
                if let m = metric {
                    tileContent
                        .onTapGesture { onTap?(m) }
                } else {
                    tileContent
                }
            }
        }

        private var tileContent: some View {
            VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                if let vals = sparkValues, vals.compactMap({ $0 }).count >= 3 {
                    Sparkline(values: vals, minSpan: sparkSpan, accessibilityLabel: sparkLabel)
                        .frame(width: 44, height: 18)
                        .opacity(0.5)
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(value)
                    .font(isDateTime ? .subheadline.weight(.semibold) : .title2.weight(.bold))
                    .lineLimit(isDateTime ? 2 : 1)
                    .multilineTextAlignment(.leading)
                    .minimumScaleFactor(isDateTime ? 0.82 : 0.75)

                if !unit.isEmpty {
                    Text(unit)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let deltaText {
                let color: Color = {
                    switch tone {
                    case .favorable:   return Color.green.opacity(0.8)
                    case .unfavorable: return Color.orange.opacity(0.9)
                    case .neutral:     return Color.secondary.opacity(0.6)
                    }
                }()
                Text(deltaSuffix.isEmpty ? deltaText : "\(deltaText) \(deltaSuffix)")
                    .font(.caption2.weight(.medium))
                    .foregroundColor(color)
            }
        }
        .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(.systemBackground))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.black.opacity(0.06), lineWidth: 1)
                )
                .overlay(alignment: .bottomTrailing) {
                    if metric != nil {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary.opacity(0.5))
                            .padding(10)
                    }
                }
                
            }
        }

fileprivate struct BodyRow: View {
    let title: String
    let value: String
    let footnote: String
    let footnoteValue: String
    var onTap: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(value)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                if onTap != nil {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary.opacity(0.5))
                }
            }

            if !footnote.isEmpty {
                HStack {
                    Text(footnote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(footnoteValue)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { onTap?() }
    }
}

// internal (not fileprivate) so driver-label → detail-view routing is unit-testable.
func healthMetric(forDriverLabel label: String) -> HealthMetric? {
    switch label {
    case "RHR":               return .rhr
    case "HRV":                return .hrv
    case "Sleep":              return .sleep
    case "Sleep Efficiency":   return .sleepEfficiency
    case "Respiratory Rate":  return .respRate
    case "Wrist Temp":         return .wristTemp
    case "SpO2":                return .spo2
    default:                    return nil   // Pain, Sick — manual inputs, no detail view
    }
}

fileprivate struct DriverRow: View {
    let display: ReadinessResult.DriverDisplay
    var onTap: ((HealthMetric) -> Void)? = nil

    private var metric: HealthMetric? { healthMetric(forDriverLabel: display.label) }

    private func ordinal(_ n: Int) -> String {
        switch n {
        case 2: return "2nd"
        case 3: return "3rd"
        default: return "\(n)th"
        }
    }

    private var glyph: String {
        switch display.sentiment {
        case .positive: return "arrow.up.circle.fill"
        case .calm:     return "minus.circle"          // acknowledged, not a factor
        case .warn:     return "arrow.down.circle.fill"
        }
    }

    private var tint: Color {
        switch display.sentiment {
        case .positive: return Color.green.opacity(0.85)
        case .calm:     return Color.secondary.opacity(0.7)
        case .warn:     return Color.orange.opacity(0.85)
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: glyph)
                .font(.caption)
                .foregroundStyle(tint)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(display.label)
                        .font(.caption.weight(.semibold))

                    if display.consecutiveDays >= 2 {
                        Text("\(ordinal(display.consecutiveDays)) day")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.15))
                            .clipShape(Capsule())
                    }
                }

                Text(display.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if metric != nil {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary.opacity(0.5))
                    .padding(.top, 2)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if let m = metric { onTap?(m) }
        }
    }
}

fileprivate struct StatusPill: View {
    let title: String
    let status: ReadinessStatus

    private var bg: Color {
        switch status {
        case .green: return Color(.systemGreen).opacity(0.18)
        case .yellow: return Color(.systemOrange).opacity(0.18)
        case .red: return Color(.systemRed).opacity(0.18)
        }
    }

    var body: some View {
        Text(title)
            .font(.subheadline.weight(.bold))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(bg)
            .clipShape(Capsule())
    }
}
