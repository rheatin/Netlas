import Foundation
import SwiftUI

/// 布局结果缓存：输入（数据 + 缩放 + 相关集）不变时复用上次结果。
/// 背景：布局 compute 是纯函数但不便宜；body 会在滚动、hover、选中、窗口变化时
/// 反复求值，若每次都重算布局，滚动帧率先死在这里（2026-12-06 性能修复）。
/// 用法：视图里 @State 持有一个 memo，body 里 resolve(key:) 取结果。
final class LayoutMemo<Result> {
    private var key: Int?
    private var value: Result?

    func resolve(key: Int, compute: () -> Result) -> Result {
        if self.key == key, let value {
            return value
        }
        let result = compute()
        self.key = key
        self.value = result
        return result
    }
}

/// O(1) 布局缓存键：以数据版本号 + 本地日序号 + 作用域哈希 + 缩放与行头宽定键。
/// 任何数据编辑（含颜色、范围说明、附件等全部字段）均由 `dataRevision` 立即失效；
/// 跨午夜由 `todayDayOrdinal` 自动失效以刷新今天线；选中节点/滚动/悬停不入键，点击零重算。
func layoutKey(
    dataRevision: UInt64,
    todayDayOrdinal: Int64,
    scopeHash: Int,
    scale: CGFloat,
    headerWidth: CGFloat = 0,
    minWidth: CGFloat = 0,
    extraHash: Int = 0
) -> Int {
    var hasher = Hasher()
    hasher.combine(dataRevision)
    hasher.combine(todayDayOrdinal)
    hasher.combine(scopeHash)
    hasher.combine(scale)
    hasher.combine(headerWidth)
    hasher.combine(minWidth)
    hasher.combine(extraHash)
    return hasher.finalize()
}
