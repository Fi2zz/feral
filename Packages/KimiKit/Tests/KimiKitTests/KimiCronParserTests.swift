import Testing
@testable import KimiKit

@Suite("KimiCronParser Cron 工具输出解析")
struct KimiCronParserTests {
    @Test("CronCreate 单块无 cron_jobs 头格式")
    func cronCreateSingleBlock() throws {
        let text = """
        id: job-abc123
        cron: */5 * * * *
        humanSchedule: Every 5 minutes
        recurring: true
        nextFireAt: 2026-12-24T15:05:00+08:00
        """
        let jobs = KimiCronParser.parse(text)
        #expect(jobs.count == 1)
        let job = try #require(jobs.first)
        #expect(job.id == "job-abc123")
        #expect(job.cron == "*/5 * * * *")
        #expect(job.humanSchedule == "Every 5 minutes")
        #expect(job.recurring == true)
        #expect(job.nextFireAt == "2026-12-24T15:05:00+08:00")
        #expect(job.nextFireAtDate != nil)
        #expect(job.prompt == nil)
        #expect(job.stale == nil)

        #expect(KimiCronParser.parseCreate(text) == job)
        #expect(KimiCronParser.parse("id: only-id\nno cron").isEmpty)
    }

    @Test("CronList 多块 --- 分隔、多行 prompt、unknown key 续行与 JSON 字符串解码")
    func cronListMultiBlock() throws {
        let text = """
        cron_jobs: 2
        id: j1
        cron: 0 9 * * *
        humanSchedule: Every day at 9:00 AM
        prompt: "Daily standup\\nCheck metrics: all good"
        nextFireAt: null
        recurring: true
        ageDays: 7.01
        stale: true
        ---
        id: j2
        cron: 0 * * * *
        humanSchedule: Every hour
        prompt: 检查构建状态
        注意不要触发部署
        extraKey: 这行属于 prompt 续行
        nextFireAt: 2026-12-24T16:00:00Z
        recurring: false
        ageDays: 0.50
        stale: false
        """
        let jobs = KimiCronParser.parse(text)
        #expect(jobs.count == 2)

        let j1 = jobs[0]
        #expect(j1.id == "j1")
        #expect(j1.prompt == "Daily standup\nCheck metrics: all good")
        #expect(j1.nextFireAt == nil)
        #expect(j1.nextFireAtDate == nil)
        #expect(j1.recurring == true)
        #expect(j1.stale == true)
        #expect(j1.ageDays == 7.01)

        let j2 = jobs[1]
        #expect(j2.id == "j2")
        #expect(j2.prompt == "检查构建状态\n注意不要触发部署\nextraKey: 这行属于 prompt 续行")
        #expect(j2.nextFireAt == "2026-12-24T16:00:00Z")
        #expect(j2.nextFireAtDate != nil)
        #expect(j2.recurring == false)
        #expect(j2.stale == false)
        #expect(j2.ageDays == 0.5)
    }

    @Test("CronList 0 个任务、无关文本与 CRLF 容错")
    func cronListEmptyAndGarbage() {
        #expect(KimiCronParser.parse("cron_jobs: 0\nNo cron jobs scheduled.").isEmpty)
        #expect(KimiCronParser.parse("").isEmpty)
        #expect(KimiCronParser.parse("一些普通工具输出\nid: 没有cron").isEmpty)
        // CRLF 换行容错
        let crlf = "id: crlf1\r\ncron: * * * * *\r\nrecurring: false\r\nnextFireAt: null\r\n"
        let jobs = KimiCronParser.parse(crlf)
        #expect(jobs.count == 1)
        #expect(jobs.first?.id == "crlf1" && jobs.first?.recurring == false)
    }

    @Test("CronDelete 输出解析已删除任务 id")
    func cronDeleteParsing() {
        #expect(KimiCronParser.parseDeletedID("Deleted cron job job-42.") == "job-42")
        #expect(KimiCronParser.parseDeletedID("  Deleted cron job job.42. \n") == "job.42")
        #expect(KimiCronParser.parseDeletedID("Deleted cron job 没有句号") == nil)
        #expect(KimiCronParser.parseDeletedID("Created cron job x.") == nil)
        #expect(KimiCronParser.parseDeletedIDs("Deleted cron job a.\nDeleted cron job b.") == ["a", "b"])
    }
}
