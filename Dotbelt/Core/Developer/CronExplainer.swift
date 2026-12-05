import Foundation

/// Says in plain words what a cron line means, and lists the next times it will run. It reads the usual
/// five fields, with names, lists, ranges and steps, and words such as @daily. A sixth field for seconds
/// is refused. On the days the clocks change it does what the cron on a Mac does: a job set for a time
/// that is skipped runs as soon as the clocks have jumped, one set for a time that comes twice runs the
/// first time only, and jobs with a * for the minute or the hour simply follow the clock.
struct CronExplainer: TextTool {
    let info = ToolInfo(
        id: "cron-explainer", name: "Cron Explainer", summary: "Say what a cron line means and when it runs next.",
        group: .developer, symbol: "calendar.badge.clock", words: ["crontab", "schedule", "job", "timer", "every", "repeat", "launchd", "when"]
    )
    let slots = [TextSlot(key: "line", label: "Cron line", prompt: "Such as */15 9-17 * * 1-5", tall: false)]

    func run(_ input: [String: String], _ settings: Settings) -> TextResult {
        run(input, settings, now: Date(), zone: .current)
    }

    /// The same, at a moment and in a time zone that are given.
    func run(_ input: [String: String], _ settings: Settings, now: Date, zone: TimeZone) -> TextResult {
        let lines = (input["line"] ?? "").split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !lines.isEmpty else { return TextResult() }
        // In a whole crontab, comments and lines that set a variable are passed over.
        let jobs = lines.filter { !$0.hasPrefix("#") && !CronExplainer.setsVariable($0) }
        guard let first = jobs.first else {
            return TextResult(text: "There is no cron line here, only comments or settings.", status: "NOT A CRON LINE", failed: true)
        }
        guard jobs.count == 1 else { return several(jobs, now: now, zone: zone) }

        let schedule: Schedule
        do {
            schedule = try CronExplainer.read(first)
        } catch let mistake as Mistake {
            return TextResult(text: mistake.what, status: mistake.status, failed: true)
        } catch {
            return TextResult(text: "This is not a cron line.", status: "NOT A CRON LINE", failed: true)
        }
        let meaning = CronExplainer.explain(schedule)
        if schedule.reboot { return TextResult(text: meaning, status: "AT STARTUP") }
        let times = CronExplainer.next(schedule, after: now, in: zone, count: 5)
        guard let soonest = times.first else {
            return TextResult(text: meaning + "\n\nIt never runs: no such date exists.", status: "NEVER RUNS")
        }
        let heading = "Next runs, by the clock in \(zone.identifier)"
        let rows = times.map { CronExplainer.written($0, in: zone) }
        return TextResult(
            text: meaning + "\n\n" + heading + "\n" + rows.joined(separator: "\n"),
            status: "NEXT RUN " + TimestampConverter.away(from: now, to: soonest).uppercased(),
            marks: [Mark(range: NSRange(location: meaning.utf16.count + 2, length: heading.utf16.count), kind: .quiet)]
        )
    }

    /// A whole crontab: each line with what it means and when it runs next.
    private func several(_ jobs: [String], now: Date, zone: TimeZone) -> TextResult {
        var text = "", marks: [Mark] = [], wrong = 0
        let shown = jobs.prefix(CronExplainer.most)
        for job in shown {
            if !text.isEmpty { text += "\n\n" }
            marks.append(Mark(range: NSRange(location: text.utf16.count, length: job.utf16.count), kind: .quiet))
            text += job + "\n  "
            do {
                let schedule = try CronExplainer.read(job)
                text += CronExplainer.explain(schedule)
                if schedule.reboot { continue }
                let soonest = CronExplainer.next(schedule, after: now, in: zone, count: 1).first
                text += "\n  " + (soonest.map { "Next: " + CronExplainer.written($0, in: zone) } ?? "It never runs: no such date exists.")
            } catch {
                wrong += 1
                text += (error as? Mistake)?.what ?? "This is not a cron line."
            }
        }
        if jobs.count > shown.count { text += "\n\nand \(jobs.count - shown.count) more lines" }
        var status = "\(shown.count) LINES"
        if wrong > 0 { status += " · \(wrong) \(wrong == 1 ? "MISTAKE" : "MISTAKES")" }
        return TextResult(text: text, status: status, failed: wrong == shown.count, marks: marks)
    }

    /// The most lines of a crontab that are explained.
    private static let most = 200

    /// Something wrong with a cron line: what, in words, and a few words for the display.
    struct Mistake: Error {
        let what: String
        let status: String
    }

    /// When a job runs: the minutes, hours, days, months and days of the week it is set for.
    struct Schedule {
        var minutes = [Bool](repeating: false, count: 60)
        var hours = [Bool](repeating: false, count: 24)
        /// Days of the month, by their number; place 0 is not used.
        var days = [Bool](repeating: false, count: 32)
        var months = [Bool](repeating: false, count: 13)
        /// Days of the week, Sunday first.
        var weekdays = [Bool](repeating: false, count: 7)
        // Whether each field was written starting with a star. Cron treats those differently.
        var minuteStar = false, hourStar = false, dayStar = false, weekdayStar = false
        /// Set for @reboot, which is not a time at all.
        var reboot = false

        /// Whether the job runs on a day. When the day of the month and the day of the week are both
        /// set, either one will do; a field that starts with a star must always agree.
        func runs(day: Int, weekday: Int) -> Bool {
            dayStar || weekdayStar ? days[day] && weekdays[weekday] : days[day] || weekdays[weekday]
        }
    }

    private static let fields: [(name: String, plural: String, range: ClosedRange<Int>, names: [String])] = [
        ("minute", "minutes", 0...59, []), ("hour", "hours", 0...23, []), ("day of month", "days of the month", 1...31, []),
        ("month", "months", 1...12, ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"]),
        ("day of week", "days of the week", 0...7, ["SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT"]),
    ]
    private static let words = [
        "@yearly": "0 0 1 1 *", "@annually": "0 0 1 1 *", "@monthly": "0 0 1 * *", "@weekly": "0 0 * * 0", "@daily": "0 0 * * *",
        "@midnight": "0 0 * * *", "@hourly": "0 * * * *",
    ]

    /// Whether a line of a crontab sets a variable, such as MAILTO=me, and so is not a job.
    private static func setsVariable(_ line: String) -> Bool {
        guard let equals = line.firstIndex(of: "="), let first = line.first, first.isLetter || first == "_" else { return false }
        return line[..<equals].allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == " " }
    }

    /// Whether a word could be one of the fields of a cron line, and not the start of a command.
    private static func looksLikeField(_ word: String) -> Bool {
        let known = Set(fields[3].names + fields[4].names + ["L", "W"])
        var letters = "", some = false
        for character in word.uppercased() + " " {
            if character.isLetter {
                letters.append(character)
                continue
            }
            if !letters.isEmpty {
                guard known.contains(letters) else { return false }
                letters = ""
                some = true
            }
            if character == " " { continue }
            guard character.isASCII, character.isNumber || "*/,-?#".contains(character) else { return false }
            some = some || character.isNumber || character == "*" || character == "?"
        }
        return some
    }

    /// Reads a cron line. What follows the five fields is taken to be the command, and is passed over.
    static func read(_ line: String) throws -> Schedule {
        var parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard let first = parts.first else { throw Mistake(what: "There is nothing here to read.", status: "NOT A CRON LINE") }
        if first.hasPrefix("@") {
            if first.lowercased() == "@reboot" { return Schedule(reboot: true) }
            guard let same = words[first.lowercased()] else {
                throw Mistake(
                    what: "\"\(first)\" is not one of cron's words. Those are @yearly, @monthly, @weekly, @daily, @hourly and @reboot.",
                    status: "NOT A CRON WORD"
                )
            }
            parts = same.split(separator: " ").map(String.init)
        }
        guard parts.count >= 5 else {
            throw Mistake(
                what: "A cron line has five fields: minute, hour, day of month, month and day of week. This has \(parts.count).",
                status: "NOT A CRON LINE"
            )
        }
        if parts.count == 6 || parts.count == 7, parts.allSatisfy(looksLikeField) {
            throw Mistake(
                what: "This has \(parts.count == 6 ? "six" : "seven") fields. Lines with a field for seconds or for years are not read here: "
                    + "give only the usual five, which are minute, hour, day of month, month and day of week.",
                status: parts.count == 6 ? "SIX FIELDS" : "SEVEN FIELDS"
            )
        }
        var schedule = Schedule()
        schedule.minutes = try values(parts[0], 0)
        schedule.hours = try values(parts[1], 1)
        schedule.days = try values(parts[2], 2)
        schedule.months = try values(parts[3], 3)
        let weekdays = try values(parts[4], 4)
        // 0 and 7 are both Sunday.
        schedule.weekdays = (0..<7).map { weekdays[$0] || ($0 == 0 && weekdays[7]) }
        schedule.minuteStar = parts[0].hasPrefix("*")
        schedule.hourStar = parts[1].hasPrefix("*")
        schedule.dayStar = parts[2].hasPrefix("*") || parts[2].hasPrefix("?")
        schedule.weekdayStar = parts[4].hasPrefix("*") || parts[4].hasPrefix("?")
        return schedule
    }

    /// The numbers one field stands for: a list of single numbers, ranges and stars, each with a step
    /// if it has one. The answer has a place for every number up to the largest the field takes.
    private static func values(_ text: String, _ index: Int) throws -> [Bool] {
        let field = fields[index]
        let status = "BAD " + field.name.uppercased()
        func wrong(_ what: String) -> Mistake { Mistake(what: what, status: status) }
        func number(_ word: Substring) throws -> Int {
            if let place = field.names.firstIndex(of: word.uppercased()) { return index == 3 ? place + 1 : place }
            guard !word.isEmpty else { throw wrong("The \(field.name) field has \"\(text)\" in it, which cannot be read.") }
            guard word.allSatisfy({ $0.isASCII && $0.isNumber }), let value = Int(word) else {
                if word.allSatisfy({ $0.isNumber || "LW#".contains($0.uppercased()) }) {
                    throw wrong("The \(field.name) field has \"\(text)\" in it. L, W and # belong to another kind of cron and are not read here.")
                }
                throw wrong(
                    "The \(field.name) field has \"\(word)\" in it, which is not a number"
                        + (field.names.isEmpty ? "." : " or a name such as \(field.names[1]).")
                )
            }
            guard field.range.contains(value) else {
                throw wrong(
                    "The \(field.name) field cannot be \(value): \(field.plural) go from \(field.range.lowerBound) to \(field.range.upperBound)"
                        + (index == 4 ? ", where 0 and 7 are both Sunday." : ".")
                )
            }
            return value
        }

        var set = [Bool](repeating: false, count: field.range.upperBound + 1)
        for item in text.split(separator: ",", omittingEmptySubsequences: false) {
            guard !item.isEmpty else { throw wrong("The \(field.name) field has a comma with nothing beside it.") }
            let halves = item.split(separator: "/", omittingEmptySubsequences: false)
            var step = 1
            if halves.count > 1 {
                guard halves.count == 2, halves[1].allSatisfy({ $0.isASCII && $0.isNumber }), let size = Int(halves[1]), size >= 1 else {
                    throw wrong("In the \(field.name) field, the step in \"\(item)\" must be a whole number, 1 or more.")
                }
                step = size
            }
            var low = field.range.lowerBound, high = field.range.upperBound
            if halves[0] == "*" || (halves[0] == "?" && (index == 2 || index == 4)) {
                // Every value. For the day of the week that is Sunday to Saturday, counted once.
                if index == 4 { high = 6 }
            } else {
                let ends = halves[0].split(separator: "-", omittingEmptySubsequences: false)
                guard ends.count <= 2 else { throw wrong("The \(field.name) field has \"\(item)\" in it, which is not a range such as 1-5.") }
                low = try number(ends[0])
                if ends.count == 2 {
                    high = try number(ends[1])
                    guard low <= high else { throw wrong("In the \(field.name) field, the range \(halves[0]) runs backwards.") }
                } else if halves.count == 1 {
                    high = low
                } else if index == 4 {
                    high = 6
                }
            }
            for value in stride(from: low, through: high, by: step) { set[value] = true }
        }
        return set
    }

    // MARK: In words

    /// What a schedule means, in a sentence.
    static func explain(_ schedule: Schedule) -> String {
        if schedule.reboot { return "Once, each time the computer starts" }
        let minutes = (0..<60).filter { schedule.minutes[$0] }
        var hours = (0..<24).filter { schedule.hours[$0] }
        func clock(_ hour: Int, _ minute: Int) -> String { "\(hour):\(minute < 10 ? "0" : "")\(minute)" }
        func past(_ minute: Int) -> String { "\(minute) \(minute == 1 ? "minute" : "minutes") past the hour" }
        let hourRuns = runs(hours)

        var time: String
        if minutes.count == 1 {
            let minute = minutes[0]
            if hours.count == 24 {
                time = minute == 0 ? "Every hour, on the hour" : "Every hour, at \(past(minute))"
            } else if hours.count > 4, let step = step(hours, of: 24) {
                time = "Every \(step.every) hours, starting at \(clock(step.from, minute))"
            } else if hours.count <= 4 || hourRuns.allSatisfy({ $0.count == 1 }) {
                time = "At " + list(hours.map { clock($0, minute) })
            } else {
                time = "Every hour " + list(hourRuns.map {
                    $0.count == 1 ? "at \(clock($0.lowerBound, minute))" : "from \(clock($0.lowerBound, minute)) to \(clock($0.upperBound, minute))"
                })
            }
        } else if hours.count < 24, minutes.count * hours.count <= 4 {
            time = "At " + list(hours.flatMap { hour in minutes.map { clock(hour, $0) } })
        } else {
            if minutes.count == 60 {
                time = "Every minute"
            } else if let step = step(minutes, of: 60) {
                time = "Every \(step.every) minutes"
                if step.from > 0 { time += ", starting at \(past(step.from))" } else if 60 % step.every != 0 { time += ", starting on the hour" }
            } else if let run = runs(minutes).first, run.count == minutes.count {
                if hours.count == 1 {
                    // One stretch of minutes in one hour is said with its clock times, and needs no more.
                    time = "Every minute from \(clock(hours[0], run.lowerBound)) to \(clock(hours[0], run.upperBound))"
                    hours = []
                } else {
                    time = "Every minute from \(run.lowerBound) to \(past(run.upperBound))"
                }
            } else {
                time = "At \(list(minutes.map(String.init))) minutes past the hour"
            }
            if !hours.isEmpty, hours.count < 24 {
                if hours.count > 6, let step = step(hours, of: 24) {
                    time += ", in every \(ordinal(step.every)) hour from \(clock(step.from, 0))"
                } else if hours.count > 1, hourRuns.allSatisfy({ $0.count == 1 }) {
                    time += ", in the hours that start at " + list(hours.map { clock($0, 0) })
                } else {
                    time += ", " + list(hourRuns.map { "from \(clock($0.lowerBound, 0)) to \(clock($0.upperBound, 59))" })
                }
            }
        }

        let days = (1...31).filter { schedule.days[$0] }, months = (1...12).filter { schedule.months[$0] }
        // Monday first, as the week is usually said.
        let weekdays = [1, 2, 3, 4, 5, 6, 0].filter { schedule.weekdays[$0] }
        let either = !(schedule.dayStar || schedule.weekdayStar)
        var day = "", month = ""
        if either ? (days.count == 31 || weekdays.count == 7) : (days.count == 31 && weekdays.count == 7) {
            day = ""
        } else if days.count == 31 {
            day = week(weekdays)
        } else if weekdays.count == 7 {
            day = monthDays(days)
            if days.count == 1, months.count == 1 {
                day = "on \(days[0]) \(monthNames[months[0] - 1])"
                month = "-"
            }
        } else {
            day = monthDays(days) + (either ? ", and also " : ", but only ") + week(weekdays)
        }
        if month == "-" {
            month = ""
        } else if months.count < 12 {
            let monthRuns = runs(months)
            if monthRuns.count == 1, months.count >= 3 {
                month = "from \(monthNames[months[0] - 1]) to \(monthNames[months[months.count - 1] - 1])"
            } else {
                month = "in " + list(months.map { monthNames[$0 - 1] })
            }
        }
        if day.isEmpty, month.isEmpty, time.hasPrefix("At ") { day = "every day" }
        return [time, day, month].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private static let monthNames = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
    private static let dayNames = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

    /// Days of the month in words: "on the 1st and 15th of the month".
    private static func monthDays(_ days: [Int]) -> String {
        if days.count > 2, let step = step(days.map { $0 - 1 }, of: 31) {
            return "on every \(ordinal(step.every)) day of the month, from the \(ordinal(step.from + 1))"
        }
        if days.count >= 3, runs(days).count == 1 { return "from the \(ordinal(days[0])) to the \(ordinal(days[days.count - 1])) of the month" }
        return "on the \(list(days.map(ordinal))) of the month"
    }

    /// Days of the week in words: "Monday to Friday", or "on Saturdays and Sundays". They are given
    /// Monday first.
    private static func week(_ weekdays: [Int]) -> String {
        // Three days or more in a row, which may run over the weekend, are said as a stretch.
        let starts = weekdays.filter { !weekdays.contains(($0 + 6) % 7) }
        if weekdays.count >= 3, starts.count == 1 {
            return "\(dayNames[starts[0]]) to \(dayNames[(starts[0] + weekdays.count - 1) % 7])"
        }
        return "on " + list(weekdays.map { dayNames[$0] + "s" })
    }

    /// Numbers that follow each other, as stretches: 1, 2, 3, 7 is 1...3 and 7...7.
    private static func runs(_ values: [Int]) -> [ClosedRange<Int>] {
        var found: [ClosedRange<Int>] = []
        for value in values {
            if let last = found.last, last.upperBound + 1 == value {
                found[found.count - 1] = last.lowerBound...value
            } else {
                found.append(value...value)
            }
        }
        return found
    }

    /// Whether numbers below `size` are evenly spaced all the way round, such as 0, 15, 30, 45 of 60:
    /// where they start, and how far apart they are.
    private static func step(_ values: [Int], of size: Int) -> (from: Int, every: Int)? {
        guard values.count >= 2 else { return nil }
        let every = values[1] - values[0]
        guard every >= 2, values[0] < every, values[values.count - 1] + every >= size,
              !values.indices.dropFirst().contains(where: { values[$0] - values[$0 - 1] != every })
        else { return nil }
        return (values[0], every)
    }

    /// "a", "a and b", "a, b and c".
    private static func list(_ items: [String]) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
    }

    /// "1st", "2nd", "3rd", "4th", "11th", "21st".
    private static func ordinal(_ number: Int) -> String {
        let end = number % 100 >= 11 && number % 100 <= 13 ? "th" : ["th", "st", "nd", "rd"][number % 10 < 4 ? number % 10 : 0]
        return "\(number)\(end)"
    }

    // MARK: The next runs

    /// The next moments after `now` at which a schedule runs, by the clock of a time zone. It looks
    /// 150 years ahead and no further.
    static func next(_ schedule: Schedule, after now: Date, in zone: TimeZone, count: Int) -> [Date] {
        guard !schedule.reboot else { return [] }
        let start = Int(now.timeIntervalSince1970.rounded(.down))
        func offset(_ moment: Int) -> Int { zone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(moment))) }
        func floored(_ value: Int, _ by: Int) -> Int { value >= 0 ? value / by : -((-value + by - 1) / by) }
        let minutes = (0..<60).filter { schedule.minutes[$0] }, hours = (0..<24).filter { schedule.hours[$0] }
        // A job with no star for the minute or the hour is set for fixed times of day.
        let fixed = !schedule.minuteStar && !schedule.hourStar
        let today = floored(start + offset(start), 86400)
        var found: [Int] = []

        for day in today..<(today + 150 * 366) {
            let date = CronExplainer.date(day)
            guard schedule.months[date.month], schedule.runs(day: date.day, weekday: floored(day + 4, 7) * -7 + day + 4) else { continue }
            // How far the clock is from UTC before and after any change on this day.
            let before = offset(day * 86400 - 86400), after = offset(day * 86400 + 2 * 86400)
            var moments: Set<Int> = []
            for hour in hours {
                for minute in minutes {
                    let wall = day * 86400 + hour * 3600 + minute * 60
                    let early = wall - before, late = wall - after
                    let isEarly = offset(early) == before, isLate = before != after && offset(late) == after
                    if isEarly {
                        moments.insert(early)
                        // The clock shows this time twice. Only a job that follows the clock runs both times.
                        if isLate, !fixed { moments.insert(late) }
                    } else if isLate {
                        moments.insert(late)
                    } else if fixed {
                        // The clock skips this time: the job runs at the moment the clocks jump.
                        var low = min(early, late), high = max(early, late)
                        while high - low > 1 {
                            let middle = (low + high) / 2
                            if offset(middle) == before { low = middle } else { high = middle }
                        }
                        moments.insert(high)
                    }
                }
            }
            found.append(contentsOf: moments.filter { $0 > start }.sorted())
            if found.count >= count { break }
        }
        return found.prefix(count).map { Date(timeIntervalSince1970: Double($0)) }
    }

    /// The date of a day counted from the first of January 1970.
    private static func date(_ day: Int) -> (year: Int, month: Int, day: Int) {
        let shifted = day + 719_468
        let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
        let dayOfEra = shifted - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let shiftedMonth = (5 * dayOfYear + 2) / 153
        let month = shiftedMonth < 10 ? shiftedMonth + 3 : shiftedMonth - 9
        return (yearOfEra + era * 400 + (month <= 2 ? 1 : 0), month, dayOfYear - (153 * shiftedMonth + 2) / 5 + 1)
    }

    /// A run as it is listed: "Mon 16 Nov 2026  09:00  UTC+1".
    private static func written(_ date: Date, in zone: TimeZone) -> String {
        TimestampConverter.written(date, "EEE dd MMM yyyy  HH:mm", in: zone) + "  " + TimestampConverter.offset(of: zone, at: date)
    }
}
