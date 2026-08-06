import Foundation

/// 在批次進來時就地過濾的單日收集器。
///
/// 分日規則：數量樣本與 workout 只留 start 落在顯示日的；睡眠留顯示日 ±1 天的，
/// 讓彙整器能完整分組跨午夜的相鄰 session，再自行忽略不歸屬的。
/// probe 的單日檢視與同步的髒日重算都用它，兩邊的分日規則永遠一致。
public actor SampleCollector {
    private let quantityDates: Set<CalendarDate>
    private let sleepDates: Set<CalendarDate>
    private let timeZone: TimeZone
    private var quantities: [QuantitySample] = []
    private var sleep: [SleepSample] = []
    private var workouts: [WorkoutSample] = []

    public init(displayDate: CalendarDate, timeZone: TimeZone) {
        self.timeZone = timeZone
        self.quantityDates = [displayDate]
        // 位移解析不出來時退回顯示日本身：集合裡多一個重複元素無害，
        // 而漏掉相鄰日只會讓跨午夜睡眠分組不完整。
        self.sleepDates = [
            displayDate.adding(days: -1, in: timeZone) ?? displayDate,
            displayDate,
            displayDate.adding(days: 1, in: timeZone) ?? displayDate
        ]
    }

    public func ingest(_ batch: HealthReadBatch) {
        switch batch.payload {
        case .quantity(let samples):
            quantities += samples.filter { quantityDates.contains(CalendarDate($0.start, in: timeZone)) }
        case .sleep(let samples):
            sleep += samples.filter { sleepDates.contains(CalendarDate($0.start, in: timeZone)) }
        case .workouts(let samples):
            workouts += samples.filter { quantityDates.contains(CalendarDate($0.start, in: timeZone)) }
        }
    }

    public func collected() -> ([QuantitySample], [SleepSample], [WorkoutSample]) {
        (quantities, sleep, workouts)
    }
}
