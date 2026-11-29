import SwiftUI
import ChiefCore
import ChiefPluginUI

struct Execution {
    let minute: Int
    let title: String
    let reply: String

    var id: JSONText { JSONText("receipt-\(minute)") }
    var time: Double { 1_795_914_000_000 + Double(minute) * 60_000 }

    @MainActor func row(reader: Reader) -> ThreadConversationRow {
        let completed = time + 42_000
        let turn = ThreadDetailTurn(id: id,
            author: .object(["model": .text("GPT-6"), "effort": .text("high")]),
            rows: [.init(id: JSONText(id.string + "-reply"), kind: .content,
                         node: AnyView(NativeMarkdownView(text: reply, openExternal: { _ in })),
                         finalReply: true)],
            createdAt: time, updatedAt: completed, status: "已完成", completedAt: completed, active: false)
        return ThreadConversationRow(id: id, createdAt: time,
            execution: .init(id: id, title: title, prompt: "", answer: reply, completedAt: completed),
            node: AnyView(turn.background(ScrollMarker(reader: reader, id: id))))
    }

    // The harness supplies the execution index in chronological order.
    static let history = [
        Execution(minute: 0, title: "确认收据导出的范围", reply: """
        这轮只处理门店每天交给财务的收据 CSV。顾客收到的邮件和纸质小票继续沿用原来的格式。

        样本取自周五的三笔订单，分别覆盖普通购买、折扣和部分退款。明天对账时，财务可以直接用订单号找到对应的原始收据。
        """),
        Execution(minute: 17, title: "追踪两分钱的对账差额", reply: """
        周五的三份收据里，差额集中在一笔同时包含折扣和两档税率的订单。我把收银端展示的金额、结算流水和导出行放在一起重新核过一遍。

        ### 从原始订单开始

        订单 R-1048 包含两件烘焙食品和一只马克杯。顾客使用整单优惠券，结算流水只记录了一次实收。收银小票上的三行加起来与流水一致。

        ### 差额怎样出现

        导出器先按品类分摊优惠，再给每一项计算税额。折扣分摊的中间值被提前保留两位小数，计算税额时又舍入一次。两个步骤各带走了一分钱。

        ### 对照两种计算路径

        - 收银端把订单总额固定到实际结算值。
        - 导出任务根据商品现价重新计算优惠分摊。
        - 财务脚本逐行累加导出的净额、税额和实收。

        ### 排除时间和币种

        流水的入账日比门店营业日晚一天，但用相同订单号连接以后，差额仍然存在。所有行都使用同一币种，没有发生外币转换。

        ### 可以重现的最小样本

        保留两种税率、一个整单优惠和三行不同单价就能重现。移除优惠券之后，两条路径给出的金额完全一致。

        ### 给下一轮留的基准

        已把结算流水和小票行一起做成固定样本。修正导出时可以直接逐列核对，即使商品目录之后调整价格，这笔历史订单仍然有确定的答案。
        """),
        Execution(minute: 39, title: "让导出金额与收据逐行一致", reply: """
        修正已经落在收据导出器。R-1048 的三行商品现在可以直接加总到刷卡实收，财务也能从每一行追溯当时分到的优惠。

        ### 沿用结算时的快照

        每行从已结算收据读取单价、数量和所属税档。即使门店第二天改价，再次导出昨天的订单也会得到相同结果。

        ### 把余数交给明确的一行

        优惠先按商品金额的比例分配，再把剩余的一分钱交给小数余数最大的行。余数相同时沿用原小票的行序，这样门店和财务能得到同一份明细。

        ### 财务可以核对的三列

        - **商品净额**保留该行扣除优惠后的金额。
        - **税额**沿用收据结算时采用的税档。
        - **行实收**等于该行净额加税额，逐行累计等于订单实收。

        ### 退款独立成行

        部分退款保留原始商品行的标识，并写入负数金额。这样同一只杯子先售出再退款时，两行都可以追溯；营业日合计也会自然相抵。

        ### 旧收据的处理

        早期数据只有总额的订单继续输出一行汇总，并在备注里说明缺少商品明细。导出器会保留原始金额，避免为历史交易补造精度。

        ### 样本复核

        普通购买、整单优惠和部分退款三份样本均已逐列比对。重复导出两次的行序和金额完全一致。交接给门店的文件保留了原列名，可以直接导入现有账本。
        """),
        Execution(minute: 56, title: "回放跨日退款与重复导出", reply: """
        用两个连续营业日跑完了交接回放。周五销售、周六退款的同一笔订单在两天账本里各出现一次，退款保留了指向原销售行的编号。

        ### 周五关店

        当班经理在关店前导出了三笔销售。把商品行分组后，银行卡和现金两类实收分别等于终端日结单的金额。

        ### 周六开店

        顾客退回周五购买的马克杯。收银员扫描原小票，退款使用最初成交时的单价和折扣。周六的文件中只有这笔负向流水。

        ### 连续点击导出

        同一营业日分别由两位同事导出一次。两个文件使用相同的列顺序、行标识和金额；在财务表里按行标识合并，两次导入都不会增加营业额。

        ### 再查一份旧单

        历史样本只保留订单总额。导出文件给出一行汇总和完整备注，财务人员可以据此回查存档的小票扫描件。

        ### 交接时怎样检查

        1. 从日结单抄下银行卡和现金两类实收。
        2. 按支付方式分别累加导出文件中的行实收。
        3. 打开退款行的原始订单号，核对营业日和商品数量。

        ### 留给周末值班的记录

        两天的日结单、退款收据和导出文件已经按营业日放在同一份交接记录里。值班人员可以从任意一行回到原始单据，检查这笔钱在哪一天进入账本。
        """),
        Execution(minute: 64, title: "交付门店复核清单", reply: """
        财务已经收到周五和周六的两份样本。每天关店时先核对支付方式小计，再抽查一笔折扣和一笔退款即可。

        如果账本出现差额，请记下营业日和订单号。通过这两个字段就能找到对应的收据快照。
        """)
    ]
}
