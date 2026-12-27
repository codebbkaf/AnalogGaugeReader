import Foundation

/// Why an answer was rejected before scoring. The text explains the expected format, so that a
/// language model can correct it.
public enum TaskAnswerFormatError: Error, Equatable, Sendable, CustomStringConvertible {
    case empty
    case notANumber(String)
    case notYesNo(String)

    public var description: String {
        switch self {
        case .empty:
            "答案是空的。The answer is empty."
        case .notANumber(let answer):
            "「\(answer)」不是數字：請只填數字，例如 20.5 或 -3，不要加單位或文字。"
                + " '\(answer)' is not a number: answer with digits only, e.g. 20.5 or -3, without unit or words."
        case .notYesNo(let answer):
            "「\(answer)」不是 yes 或 no：這題只能填 yes 或 no。"
                + " '\(answer)' is not yes or no: this task takes only yes or no."
        }
    }
}

/// Checks the format of answers and compares them with the correct ones.
///
/// - Numbers: within the key's tolerance (3 % of the full scale; seven-segment displays exact).
/// - yes_no and text: exactly equal, ignoring case and whitespace.
public enum TaskScorer {
    /// The answer in its canonical form, or a format error.
    ///
    /// Numbers are plain decimals (`20.5`, `-3`, `1e3`), without unit, grouping or words. yes_no
    /// answers become `yes` / `no`. Text is trimmed.
    public static func normalize(_ answer: String, as type: TaskAnswerType) throws -> String {
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw TaskAnswerFormatError.empty }
        switch type {
        case .number:
            guard let value = number(trimmed) else { throw TaskAnswerFormatError.notANumber(trimmed) }
            return TaskListGenerator.format(value)
        case .yesNo:
            let folded = comparable(trimmed)
            guard folded == "yes" || folded == "no" else { throw TaskAnswerFormatError.notYesNo(trimmed) }
            return folded
        case .text:
            return trimmed
        }
    }

    /// Whether `answer` is correct. Malformed answers are wrong.
    public static func isCorrect(_ answer: String, for key: TaskAnswerKey) -> Bool {
        guard let normalized = try? normalize(answer, as: key.answerType) else { return false }
        switch key.expected {
        case .number(let expected):
            guard let value = number(normalized) else { return false }
            // A relative 1e-9 absorbs binary rounding, so that "0.3" equals 0.1 + 0.2.
            let slack = 1e-9 * max(1, abs(expected))
            return abs(value - expected) <= key.tolerance + slack
        case .text(let expected):
            return comparable(normalized) == comparable(expected)
        }
    }

    /// A plain decimal number, or `nil` (no "inf", "nan", hex, grouping or unit).
    static func number(_ text: String) -> Double? {
        guard text.range(of: #"^[+-]?(\d+(\.\d*)?|\.\d+)([eE][+-]?\d+)?$"#, options: .regularExpression) != nil,
            let value = Double(text), value.isFinite
        else { return nil }
        return value
    }

    /// Lower case without any whitespace: "A 線" and "a線" compare equal.
    static func comparable(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }
            .map(Character.init))
    }
}

// MARK: - The sheet being filled in

/// Why `TaskSheet.fill` refused an answer.
public enum TaskSheetError: Error, Equatable, Sendable, CustomStringConvertible {
    case unknownTask(String, valid: [String])
    case malformed(taskID: String, TaskAnswerFormatError)
    case alreadySubmitted

    public var description: String {
        switch self {
        case .unknownTask(let id, let valid):
            "找不到任務 task_id「\(id)」，可用的有 \(valid.joined(separator: ", "))。"
                + " Unknown task_id '\(id)'; valid ids: \(valid.joined(separator: ", "))."
        case .malformed(let id, let error):
            "\(id)：\(error.description)"
        case .alreadySubmitted:
            "任務單已經送出，不能再修改。The task list was already submitted."
        }
    }
}

/// How many tasks were answered.
public struct TaskSubmission: Codable, Sendable, Equatable {
    public var filled: Int
    public var unfilled: Int
    public var unfilledTaskIDs: [String]

    enum CodingKeys: String, CodingKey {
        case filled, unfilled, unfilledTaskIDs = "unfilled_task_ids"
    }
}

/// The result of one task after scoring.
public struct TaskResult: Sendable, Equatable, Identifiable {
    public var task: TodayTask
    /// `nil` if the task was not filled in.
    public var answer: String?
    public var expected: TaskAnswerKey.Expected
    public var isCorrect: Bool

    public var id: String { task.taskID }
}

public struct TaskScore: Sendable, Equatable {
    public var results: [TaskResult]
    public var correct: Int { results.filter(\.isCorrect).count }
    public var total: Int { results.count }
}

/// A task list with its answer keys and the answers filled in so far (server side only).
public struct TaskSheet: Sendable, Equatable {
    public let list: TodayTaskList
    public let keys: [String: TaskAnswerKey]
    /// task_id → normalized answer.
    public private(set) var answers: [String: String] = [:]
    public private(set) var isSubmitted = false

    public init(list: TodayTaskList, keys: [String: TaskAnswerKey]) {
        self.list = list
        self.keys = keys
    }

    /// Checks the format and stores the answer; filling a task again replaces its answer.
    ///
    /// - Returns: The normalized answer.
    @discardableResult
    public mutating func fill(taskID: String, answer: String) throws -> String {
        guard !isSubmitted else { throw TaskSheetError.alreadySubmitted }
        let id = taskID.trimmingCharacters(in: .whitespaces)
        guard let task = list.tasks.first(where: { $0.taskID == id }) else {
            throw TaskSheetError.unknownTask(id, valid: list.tasks.map(\.taskID))
        }
        do {
            let normalized = try TaskScorer.normalize(answer, as: task.answerType)
            answers[id] = normalized
            return normalized
        } catch let error as TaskAnswerFormatError {
            throw TaskSheetError.malformed(taskID: id, error)
        }
    }

    public var submission: TaskSubmission {
        let unfilled = list.tasks.map(\.taskID).filter { answers[$0] == nil }
        return TaskSubmission(filled: list.tasks.count - unfilled.count, unfilled: unfilled.count, unfilledTaskIDs: unfilled)
    }

    /// Marks the sheet as sent; later `fill` calls fail.
    @discardableResult
    public mutating func submit() -> TaskSubmission {
        isSubmitted = true
        return submission
    }

    public func score() -> TaskScore {
        TaskScore(
            results: list.tasks.compactMap { task in
                guard let key = keys[task.taskID] else { return nil }
                let answer = answers[task.taskID]
                return TaskResult(
                    task: task, answer: answer, expected: key.expected,
                    isCorrect: answer.map { TaskScorer.isCorrect($0, for: key) } ?? false)
            })
    }
}
