import Foundation
import Testing

@testable import GaugeCore

@Suite struct TaskListServiceTests {
    private static let folder = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../../AnalogGaugeReader/SimulationImages").standardized
    private static let catalog = try! SimulationCatalog.load(from: folder)
    private static let day = Date(timeIntervalSince1970: 1_798_329_600)  // 2026-12-27

    private func service(seed: UInt64?) -> TaskListService {
        TaskListService(catalog: Self.catalog, seed: seed, delay: 0...0, now: { Self.day })
    }

    private func image(_ id: String) throws -> SimulationImage {
        try #require(Self.catalog.images.first { $0.id == id })
    }

    // MARK: Lists

    @Test func sameSeedGivesTheSameList() async throws {
        let first = try await service(seed: 42).fetchSheet()
        let second = try await service(seed: 42).fetchSheet()
        #expect(first == second)
        #expect(try await service(seed: 42).fetchTodayTasks() == first.list)
    }

    @Test func differentSeedsGiveDifferentLists() async throws {
        var lists: [TodayTaskList] = []
        for seed in UInt64(1)...20 {
            lists.append(try await service(seed: seed).fetchTodayTasks())
        }
        for (index, list) in lists.enumerated() {
            #expect(!lists[(index + 1)...].contains(list), "seed \(index + 1) repeats")
        }
        // Without a seed, two services almost surely differ too.
        #expect(try await service(seed: nil).fetchTodayTasks() != service(seed: nil).fetchTodayTasks())
    }

    @Test func everyListFollowsTheRules() async throws {
        var counts = Set<Int>()
        var types = Set<String>()
        for seed in UInt64(0)..<300 {
            let sheet = try await service(seed: seed).fetchSheet()
            let tasks = sheet.list.tasks
            #expect(sheet.list.date == "2026-12-27")
            #expect((4...6).contains(tasks.count), "seed \(seed)")
            counts.insert(tasks.count)
            #expect(tasks.map(\.taskID) == (1...tasks.count).map { "task-\($0)" })
            #expect(Set(tasks.map(\.imageID)).count == tasks.count, "seed \(seed): photos repeat")
            let kinds = Set(try tasks.map { try image($0.imageID).kind })
            #expect(kinds.count >= 2, "seed \(seed): \(kinds)")
            #expect(Set(sheet.keys.keys) == Set(tasks.map(\.taskID)))

            for task in tasks {
                let photo = try image(task.imageID)
                let key = try #require(sheet.keys[task.taskID])
                #expect(key.answerType == task.answerType)
                #expect(!task.question.isEmpty)
                types.insert("\(photo.kind.rawValue)/\(task.answerType.rawValue)")
                switch (photo.kind, task.answerType) {
                case (.gauge, .number), (.sevenSegment, .number):
                    #expect(key.expected == .number(photo.answers.value!))
                    #expect(task.unit == photo.answers.unit)
                case (.gauge, .yesNo), (.sevenSegment, .yesNo):
                    try checkThreshold(task, key: key, photo: photo)
                case (.chart, .number):
                    guard case .number(let value) = key.expected else { Issue.record("\(key)"); continue }
                    #expect(photo.answers.items!.contains { $0.value == value && task.question.contains($0.label) })
                case (.chart, .text):
                    let largest = photo.answers.items!.max { $0.value < $1.value }!
                    #expect(key.expected == .text(largest.label))
                default:
                    Issue.record("\(photo.id): unexpected \(task.answerType)")
                }
            }
        }
        #expect(counts == [4, 5, 6])
        #expect(types == [
            "gauge/number", "gauge/yes_no", "sevenSegment/number", "sevenSegment/yes_no", "chart/number",
            "chart/text",
        ])
    }

    /// X is printed in the question, at least 5 % of the full scale from the truth, and the key
    /// agrees with it.
    private func checkThreshold(_ task: TodayTask, key: TaskAnswerKey, photo: SimulationImage) throws {
        let match = try #require(
            task.question.firstMatch(of: /是否(大於|小於) (-?[0-9.]+(?:e[+-]?[0-9]+)?)/), "\(task.question)")
        let threshold = try #require(Double(match.2))
        let value = photo.answers.value!
        let scale = try #require(TaskListGenerator.fullScale(of: photo))
        #expect(abs(threshold - value) >= 0.05 * scale - 1e-9, "\(photo.id): \(threshold) vs \(value)")
        let truth = match.1 == "大於" ? value > threshold : value < threshold
        #expect(key.expected == .text(truth ? "yes" : "no"), "\(task.question)")
        #expect(task.question.contains("yes") && task.question.contains("no"))
    }

    @Test func theJSONHasNoAnswers() async throws {
        let response = try await service(seed: 3).get()
        #expect(response.statusCode == 200)
        let object = try #require(try JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        #expect(Set(object.keys) == ["date", "tasks"])
        let tasks = try #require(object["tasks"] as? [[String: Any]])
        for task in tasks {
            #expect(Set(task.keys) == ["task_id", "image_id", "question", "answer_type", "unit"])
        }
        let text = String(decoding: response.body, as: UTF8.self)
        print("TaskListService sample (seed 3): \(text)")
        for word in ["answer\"", "expected", "tolerance", "scaleMax", "value\""] {
            #expect(!text.contains(word), "\(word)")
        }
        #expect(try await service(seed: 3).get("/api/v1/answers").statusCode == 404)
    }

    @Test func theAPIIsSlowLikeANetwork() async throws {
        let api = TaskListService(catalog: Self.catalog, seed: 5)
        let clock = ContinuousClock()
        var delays: [Double] = []
        for _ in 0..<3 {
            let elapsed = try await clock.measure { _ = try await api.fetchTodayTasks() }
            let delay = try #require(await api.lastDelay)
            delays.append(delay)
            #expect((0.3...1.0).contains(delay), "\(delay)")
            // No upper bound on the wall clock: a busy test process can wake a sleep late.
            #expect(elapsed >= .seconds(delay), "\(elapsed) < \(delay)")
        }
        #expect(Set(delays).count == delays.count, "the delay is random")
    }

    @Test func thresholdsAreRoundAndFarEnough() {
        var random = SplitMix64(seed: 9)
        for (value, scale, range) in [
            (20.5, 25.0, 0.0...25.0), (0.0, 300.0, 0.0...300.0), (7.0, 7.0, 0.0...7.0), (1.25, 6.0, 0.0...6.0),
        ] {
            for _ in 0..<200 {
                let x = TaskListGenerator.threshold(near: value, scale: scale, within: range, using: &random)
                #expect(abs(x - value) >= 0.05 * scale - 1e-9)
                #expect(range.contains(x), "\(x) outside \(range)")
            }
        }
        #expect(TaskListGenerator.niceStep(below: 0.625) == 0.5)
        #expect(TaskListGenerator.niceStep(below: 7.5) == 5)
        #expect(TaskListGenerator.niceStep(below: 0.15) == 0.1)
        #expect(TaskListGenerator.niceStep(below: 2.5) == 2)
    }

    @Test func fullScales() throws {
        #expect(TaskListGenerator.fullScale(of: try image("gauge-01")) == 25)
        #expect(TaskListGenerator.fullScale(of: try image("sevenseg-01")) == 100)  // 22.9
        #expect(TaskListGenerator.fullScale(of: try image("sevenseg-06")) == 10)  // -0.4
        #expect(TaskListGenerator.fullScale(of: try image("chart-09")) == 508)
        // "-1.234567 -89" has no single number to type.
        #expect(!TaskListGenerator.isUsable(try image("sevenseg-10")))
        #expect(TaskListGenerator.isUsable(try image("sevenseg-09")))  // "12345678."
    }

    // MARK: Scoring

    @Test func numbersAllowThreePercentOfFullScale() async throws {
        // gauge-01: 20.5 bar on a 0–25 scale → ±0.75.
        let gauge = TaskAnswerKey(taskID: "t", answerType: .number, expected: .number(20.5), tolerance: 0.75)
        for answer in ["20.5", "19.75", "21.25", " 21 ", "+20.5", "2.05e1"] {
            #expect(TaskScorer.isCorrect(answer, for: gauge), "\(answer)")
        }
        for answer in ["19.7", "21.3", "0", "20.5 bar"] {
            #expect(!TaskScorer.isCorrect(answer, for: gauge), "\(answer)")
        }
        // The generated keys use 3 % of the full scale; seven-segment displays are exact.
        for seed in UInt64(0)..<100 {
            let sheet = try await service(seed: seed).fetchSheet()
            for task in sheet.list.tasks where task.answerType == .number {
                let photo = try image(task.imageID)
                let expected = photo.kind == .sevenSegment ? 0 : 0.03 * TaskListGenerator.fullScale(of: photo)!
                #expect(abs(sheet.keys[task.taskID]!.tolerance - expected) < 1e-9, "\(photo.id)")
            }
        }
    }

    @Test func sevenSegmentNumbersMustBeExact() {
        let key = TaskAnswerKey(taskID: "t", answerType: .number, expected: .number(22.9))
        #expect(TaskScorer.isCorrect("22.9", for: key))
        #expect(TaskScorer.isCorrect("22.90", for: key))
        #expect(!TaskScorer.isCorrect("22.8", for: key))
        #expect(!TaskScorer.isCorrect("23", for: key))
        let negative = TaskAnswerKey(taskID: "t", answerType: .number, expected: .number(-0.4))
        #expect(TaskScorer.isCorrect("-0.4", for: negative) && !TaskScorer.isCorrect("0.4", for: negative))
        let big = TaskAnswerKey(taskID: "t", answerType: .number, expected: .number(12_345_678))
        #expect(TaskScorer.isCorrect("12345678.", for: big) && !TaskScorer.isCorrect("12345677", for: big))
    }

    @Test func yesNoAndTextIgnoreCaseAndSpaces() {
        let yes = TaskAnswerKey(taskID: "t", answerType: .yesNo, expected: .text("yes"))
        for answer in ["yes", "YES", " Yes ", "y e s"] { #expect(TaskScorer.isCorrect(answer, for: yes), "\(answer)") }
        for answer in ["no", "y", "yes!", "是"] { #expect(!TaskScorer.isCorrect(answer, for: yes), "\(answer)") }
        let label = TaskAnswerKey(taskID: "t", answerType: .text, expected: .text("A 線"))
        #expect(TaskScorer.isCorrect("a線", for: label) && TaskScorer.isCorrect(" A  線", for: label))
        #expect(!TaskScorer.isCorrect("B 線", for: label))
        let movie = TaskAnswerKey(taskID: "t", answerType: .text, expected: .text("Spirited Away"))
        #expect(TaskScorer.isCorrect("spiritedaway", for: movie) && !TaskScorer.isCorrect("Spirited", for: movie))
    }

    @Test func malformedAnswersAreRejectedWithAnExplanation() throws {
        for answer in ["20.5 bar", "about 20", "1,234", "inf", "nan", "0x10", "--3", "二十"] {
            #expect(throws: TaskAnswerFormatError.notANumber(answer)) {
                try TaskScorer.normalize(answer, as: .number)
            }
        }
        for answer in ["maybe", "true", "是", "yes no"] {
            #expect(throws: TaskAnswerFormatError.notYesNo(answer)) { try TaskScorer.normalize(answer, as: .yesNo) }
        }
        for type in TaskAnswerType.allCases {
            #expect(throws: TaskAnswerFormatError.empty) { try TaskScorer.normalize("  ", as: type) }
        }
        #expect(try TaskScorer.normalize(" 20.50 ", as: .number) == "20.5")
        #expect(try TaskScorer.normalize("-3", as: .number) == "-3")
        #expect(try TaskScorer.normalize(" NO ", as: .yesNo) == "no")
        #expect(TaskAnswerFormatError.notANumber("20 bar").description.contains("數字"))
        #expect(TaskAnswerFormatError.notANumber("20 bar").description.contains("digits only"))
    }

    @Test func theSheetChecksFillsSubmitsAndScores() throws {
        let list = TodayTaskList(date: "2026-12-27", tasks: [
            TodayTask(taskID: "task-1", imageID: "gauge-01", question: "q", answerType: .number, unit: "bar"),
            TodayTask(taskID: "task-2", imageID: "gauge-02", question: "q", answerType: .yesNo, unit: "bar"),
            TodayTask(taskID: "task-3", imageID: "chart-09", question: "q", answerType: .text, unit: ""),
        ])
        var sheet = TaskSheet(list: list, keys: [
            "task-1": TaskAnswerKey(taskID: "task-1", answerType: .number, expected: .number(20.5), tolerance: 0.75),
            "task-2": TaskAnswerKey(taskID: "task-2", answerType: .yesNo, expected: .text("no")),
            "task-3": TaskAnswerKey(taskID: "task-3", answerType: .text, expected: .text("E 線")),
        ])
        #expect(throws: TaskSheetError.unknownTask("task-9", valid: ["task-1", "task-2", "task-3"])) {
            try sheet.fill(taskID: "task-9", answer: "1")
        }
        #expect(throws: TaskSheetError.malformed(taskID: "task-1", .notANumber("20 bar"))) {
            try sheet.fill(taskID: "task-1", answer: "20 bar")
        }
        #expect(sheet.answers.isEmpty)
        #expect(try sheet.fill(taskID: "task-1", answer: "21") == "21")
        #expect(try sheet.fill(taskID: " task-2 ", answer: "Yes") == "yes")
        try sheet.fill(taskID: "task-2", answer: "No")  // replaces the earlier answer
        #expect(sheet.submission == TaskSubmission(filled: 2, unfilled: 1, unfilledTaskIDs: ["task-3"]))
        #expect(sheet.submit() == TaskSubmission(filled: 2, unfilled: 1, unfilledTaskIDs: ["task-3"]))
        #expect(throws: TaskSheetError.alreadySubmitted) { try sheet.fill(taskID: "task-3", answer: "E線") }
        let score = sheet.score()
        #expect(score.total == 3 && score.correct == 2)
        #expect(score.results.map(\.isCorrect) == [true, true, false])
        #expect(score.results[2].answer == nil)
    }
}
