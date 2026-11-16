// Checks for what every tool is built on: working on several files at once.

import Foundation
import UniformTypeIdentifiers

/// Counts how many are at work at one moment, and the most there ever were.
private final class Crowd: @unchecked Sendable {
    private let lock = NSLock()
    private var now = 0
    private(set) var most = 0

    func enter() {
        lock.lock()
        now += 1
        most = max(most, now)
        lock.unlock()
    }

    func leave() {
        lock.lock()
        now -= 1
        lock.unlock()
    }
}

/// A tool that takes a moment over each file, writes the file's own name into a new file that every
/// call asks to be called the same thing, and fails on files named "bad".
private struct Dawdle: EachFileTool {
    let info = ToolInfo(id: "dawdle", name: "Dawdle", summary: "Takes its time.", group: .files, symbol: "clock")
    let accepts: [UTType] = [.item]
    let verb = "Dawdle"
    var lanes = 0
    let crowd = Crowd()

    func make(_ input: URL, _ job: Job) throws -> Output {
        crowd.enter()
        defer { crowd.leave() }
        job.progress(0.3)
        usleep(20000)
        try job.check()
        if input.lastPathComponent.hasPrefix("bad") { throw Problem("No good.") }
        let place = job.place("same", "txt")
        try Data(input.lastPathComponent.utf8).write(to: place)
        job.progress(0.9)
        return Output(source: input, file: place)
    }
}

/// What a job said about its files as it went, gathered from many threads, with how many results the
/// folder held at the moment each was told.
private final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var began: [URL] = []
    private(set) var made: [Output] = []
    /// For each result told: true when its file was already there to be opened.
    private(set) var there: [Bool] = []
    /// For each result told: how many files had begun and not yet been told as done.
    private(set) var open: [Int] = []

    func take(_ news: Job.News) {
        lock.lock()
        switch news {
        case .began(let url):
            began.append(url)
        case .made(let output):
            made.append(output)
            there.append(output.failed || output.file.map { FileManager.default.fileExists(atPath: $0.path) } == true)
            open.append(began.count - made.count)
        }
        lock.unlock()
    }
}

/// What a job said about how far along it was, gathered from many threads.
private final class Said: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []

    func add(_ value: Double) {
        lock.lock()
        values.append(value)
        lock.unlock()
    }

    var all: [Double] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}

func checkKit() {
    section("Several files at once")
    let folder = scratch.appendingPathComponent("out/kit", isDirectory: true)
    func fresh(_ name: String) -> URL {
        let url = folder.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    let inputs = (0..<40).map { URL(fileURLWithPath: "/nowhere/\($0 % 9 == 4 ? "bad" : "file")-\($0)") }

    let tool = Dawdle(), said = Said()
    let began = Date()
    let job = Job(inputs: inputs, settings: Settings(), folder: fresh("all"), report: { fraction, _ in said.add(fraction) })
    let outputs = (try? tool.run(job)) ?? []
    let took = Date().timeIntervalSince(began)
    print("     40 files of a fiftieth of a second each took \(String(format: "%.2f", took)) s, \(tool.crowd.most) at once at most (this Mac spares \(Job.spare))")
    check(outputs.count == 40 && zip(outputs, inputs).allSatisfy { $0.source == $1 }, "the results come back in the order of the files")
    let bad = outputs.filter(\.failed)
    check(bad.count == 4 && bad.allSatisfy { $0.note == "No good." && $0.file == nil }, "a file that fails says why, and does not stop the others")
    let good = outputs.filter { !$0.failed }
    check(Set(good.compactMap { $0.file?.lastPathComponent }).count == 36, "files that ask for the same name each get one of their own")
    check(good.allSatisfy { output in output.file.flatMap { try? String(contentsOf: $0, encoding: .utf8) } == output.source?.lastPathComponent },
          "and each holds what its own file made, not another's")
    check(tool.crowd.most > 1 && tool.crowd.most <= Job.spare && took < 0.6, "several are worked on at once, and no more than this Mac can spare")
    let steps = said.all
    check(steps.count > 40 && zip(steps, steps.dropFirst()).allSatisfy { $0 <= $1 } && steps.last == 1 && steps.dropLast().allSatisfy { $0 < 1 },
          "the bar only ever moves forward, and reaches the end once, at the end")

    var single = Dawdle()
    single.lanes = 1
    _ = try? single.run(Job(inputs: Array(inputs.prefix(8)), settings: Settings(), folder: fresh("one")))
    var three = Dawdle()
    three.lanes = 3
    _ = try? three.run(Job(inputs: inputs, settings: Settings(), folder: fresh("three")))
    check(single.crowd.most == 1 && three.crowd.most == 3, "a tool that asks for one lane, or three, gets just that")

    // Stopped part of the way through.
    let asked = Said()
    let halting = Dawdle()
    var stopped = false
    do {
        _ = try halting.run(Job(inputs: inputs, settings: Settings(), folder: fresh("stop"), stopped: {
            asked.add(0)
            return asked.all.count > 12
        }))
    } catch is Stopped {
        stopped = true
    } catch {}
    let left = ((try? FileManager.default.contentsOfDirectory(atPath: fresh("stop").path)) ?? []).count
    print("     stopped with \(left) of 40 files made")
    check(stopped && left < 36, "a job that is stopped stops, without finishing the rest")

    let lone = Dawdle()
    let one = (try? lone.run(Job(inputs: [inputs[0]], settings: Settings(), folder: fresh("lone")))) ?? []
    check(one.count == 1 && one[0].file?.lastPathComponent == "same.txt" && ((try? lone.run(Job(inputs: [], settings: Settings(), folder: fresh("none")))) ?? [Output()]).isEmpty,
          "one file works, and none at all gives nothing")

    // Each file's result is told as it is ready, not all at the end.
    let heard = Heard()
    var slow = Dawdle()
    slow.lanes = 4
    let told = (try? slow.run(Job(inputs: inputs, settings: Settings(), folder: fresh("news"), news: { heard.take($0) }))) ?? []
    check(heard.began.count == inputs.count && Set(heard.began) == Set(inputs), "a job says when each file is begun, once")
    check(heard.made.count == told.count && Set(heard.made.compactMap(\.source)) == Set(told.compactMap(\.source))
        && heard.made.filter(\.failed).count == told.filter(\.failed).count,
          "a job tells each file's result, the failures too, and they are the ones it gives at the end")
    check(heard.there.allSatisfy { $0 }, "a result is told only once its file is there")
    // With four at once, the first results are told while most of the files have not even begun.
    check(heard.open.first.map { $0 <= 4 } == true && heard.made.count > 8 && heard.began.count == 40
        && heard.open.prefix(8).allSatisfy { $0 <= 4 }, "results are told while the rest are still to do")
    let early = Heard()
    let halted = Said()
    _ = try? Dawdle().run(Job(inputs: inputs, settings: Settings(), folder: fresh("news-stop"), stopped: {
        halted.add(0)
        return halted.all.count > 12
    }, news: { early.take($0) }))
    let kept = ((try? FileManager.default.contentsOfDirectory(atPath: fresh("news-stop").path)) ?? []).count
    print("     stopped with \(early.made.count) results told and \(kept) files made")
    check(early.made.filter { !$0.failed }.count == kept && kept < 36, "a stopped job has told every result it finished, and no more")
}
