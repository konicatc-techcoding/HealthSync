import Foundation
import XCTest
@testable import HealthSyncCore

/// 測試共用的樣本資料，與 `Fixtures/` 底下的 JSON 一一對應。
enum SnapshotFixtures {
    static func timestamp(_ raw: String) -> ISO8601Timestamp {
        guard let value = ISO8601Timestamp(rawValue: raw) else {
            preconditionFailure("樣本時間格式錯誤：\(raw)")
        }
        return value
    }

    static func date(_ raw: String) -> CalendarDate {
        guard let value = CalendarDate(raw) else {
            preconditionFailure("樣本日期格式錯誤：\(raw)")
        }
        return value
    }

    /// 各欄位都有值的一天，對應 `daily_full.json`。
    static var full: DailyHealthSnapshot {
        DailyHealthSnapshot(
            generatedAt: timestamp("2026-08-05T21:14:03+08:00"),
            date: date("2026-08-05"),
            timezone: "Asia/Taipei",
            utcOffsetSeconds: 28800,
            sourcePriority: ["Garmin Connect", "iPhone"],
            activity: ActivitySummary(
                steps: CumulativeMetric(
                    value: 8432,
                    unit: HealthUnit.count,
                    sources: ["Garmin Connect"],
                    bySource: [
                        SourceValue(name: "Garmin Connect", value: 8432),
                        SourceValue(name: "iPhone", value: 7980)
                    ]
                ),
                walkingRunningDistance: CumulativeMetric(
                    value: 6120.5,
                    unit: HealthUnit.meter,
                    sources: ["Garmin Connect"]
                ),
                activeEnergy: CumulativeMetric(
                    value: 512.3,
                    unit: HealthUnit.kilocalorie,
                    sources: ["Garmin Connect"]
                ),
                exerciseMinutes: CumulativeMetric(
                    value: 42,
                    unit: HealthUnit.minute,
                    sources: ["Garmin Connect"]
                )
            ),
            heart: HeartSummary(
                heartRate: DistributionMetric(
                    unit: HealthUnit.countPerMinute,
                    avg: 68.2,
                    min: 48,
                    max: 141,
                    median: 65,
                    p10: 54,
                    p90: 96,
                    sampleCount: 812,
                    sources: ["Garmin Connect"]
                ),
                restingHeartRate: ScalarMetric(
                    value: 51,
                    unit: HealthUnit.countPerMinute,
                    sources: ["Garmin Connect"]
                ),
                hrvSDNN: DistributionMetric(
                    unit: HealthUnit.millisecond,
                    avg: 42.1,
                    min: 21,
                    max: 88,
                    median: 40,
                    p10: 27,
                    p90: 61,
                    sampleCount: 96,
                    sources: ["Garmin Connect"]
                ),
                bloodOxygen: DistributionMetric(
                    unit: HealthUnit.percent,
                    avg: 96.8,
                    min: 92,
                    max: 99,
                    median: 97,
                    p10: 94,
                    p90: 98,
                    sampleCount: 140,
                    sources: ["Garmin Connect"]
                ),
                respiratoryRate: DistributionMetric(
                    unit: HealthUnit.countPerMinute,
                    avg: 14.2,
                    min: 11,
                    max: 19,
                    median: 14,
                    p10: 12,
                    p90: 17,
                    sampleCount: 88,
                    sources: ["Garmin Connect"]
                ),
                vo2Max: ScalarMetric(
                    value: 44.2,
                    unit: HealthUnit.vo2Max,
                    sources: ["Garmin Connect"]
                )
            ),
            sleep: SleepSummary(
                start: timestamp("2026-08-05T23:41:00+08:00"),
                end: timestamp("2026-08-06T07:12:00+08:00"),
                timeInBedMinutes: 451,
                asleepMinutes: 412,
                stagesMinutes: SleepStages(awake: 39, rem: 88, core: 245, deep: 79, unspecified: 0),
                sources: ["Garmin Connect"]
            ),
            body: BodySummary(
                weight: ScalarMetric(value: 72.4, unit: HealthUnit.kilogram, sources: ["Garmin Connect"]),
                bodyFatPercentage: ScalarMetric(value: nil, unit: HealthUnit.percent)
            ),
            workouts: [
                Workout(
                    type: "running",
                    start: timestamp("2026-08-05T06:02:00+08:00"),
                    end: timestamp("2026-08-05T06:49:30+08:00"),
                    durationMinutes: 47.5,
                    activeEnergy: MeasurementValue(value: 480.2, unit: HealthUnit.kilocalorie),
                    distance: MeasurementValue(value: 8021.4, unit: HealthUnit.meter),
                    averageHeartRate: MeasurementValue(value: 152.1, unit: HealthUnit.countPerMinute),
                    maximumHeartRate: MeasurementValue(value: 178, unit: HealthUnit.countPerMinute),
                    source: "Garmin Connect"
                )
            ]
        )
    }

    /// 完全沒有資料的一天，對應 `daily_empty.json`。
    static var empty: DailyHealthSnapshot {
        DailyHealthSnapshot.empty(
            date: date("2026-08-06"),
            generatedAt: timestamp("2026-08-06T00:05:00+08:00"),
            timezone: "Asia/Taipei",
            utcOffsetSeconds: 28800
        )
    }

    /// 指定日期、完全沒有資料的一天，供儲存層測試組出多天資料。
    static func emptyDay(_ raw: String) -> DailyHealthSnapshot {
        DailyHealthSnapshot.empty(
            date: date(raw),
            generatedAt: timestamp("\(raw)T00:05:00+08:00"),
            timezone: "Asia/Taipei",
            utcOffsetSeconds: 28800
        )
    }

    /// 各欄位都有值的同步狀態，對應 `sync_state.json`。
    static var syncState: SyncState {
        SyncState(
            anchors: [
                "HKQuantityTypeIdentifierStepCount": "YW5jaG9yLXN0ZXBz",
                "HKCategoryTypeIdentifierSleepAnalysis": "YW5jaG9yLXNsZWVw"
            ],
            lastSyncStartedAt: timestamp("2026-08-05T21:14:03+08:00"),
            lastSuccessfulSyncAt: timestamp("2026-08-05T21:14:31+08:00"),
            backfillStartDate: date("2025-08-05"),
            pendingUploads: [date("2026-08-04"), date("2026-08-05")],
            rulesVersion: 2,
            driveFolderID: "drive-folder-1",
            driveFileIDs: ["2026-08-03": "drive-file-0803"],
            failureState: SyncState.FailureState()
        )
    }
}

enum Fixture {
    /// 讀取 `Fixtures/<name>.json`，並去掉檔尾換行，讓內容就是編碼器會產出的位元組。
    static func json(_ name: String) throws -> Data {
        guard let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures") else {
            throw FixtureError.missing(name)
        }
        var data = try Data(contentsOf: url)
        while let last = data.last, last == 0x0A || last == 0x0D {
            data.removeLast()
        }
        return data
    }

    /// 把 fixture 解析成 `[String: Any]`，供逐欄檢查用。
    static func object(_ name: String) throws -> [String: Any] {
        let data = try json(name)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw FixtureError.notAnObject(name)
        }
        return object
    }

    enum FixtureError: Error {
        case missing(String)
        case notAnObject(String)
    }
}
