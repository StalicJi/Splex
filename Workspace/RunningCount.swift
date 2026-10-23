import Foundation

/// 一個 Workspace 的終端機數量：還開著（程序活著，不論在跑或閒置）的有幾個、全部有幾個。
/// Sidebar 與 Inspector 都用它顯示，數字只有這一個定義。
struct RunningCount: Equatable {
    let running: Int
    let total: Int

    /// 全部都開著時只顯示總數，否則顯示「還開著/全部」。
    var text: String {
        running == total ? "\(total)" : "\(running)/\(total)"
    }

    var spokenText: String {
        "\(total) 個終端機，\(running) 個還開著"
    }
}
