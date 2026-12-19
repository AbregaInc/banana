#if !BANANA_PUBLIC
import Foundation

enum MailPagerFit {
    static func gap(leadingInset: Double, trailingInset: Double) -> Double {
        max(0, leadingInset) + max(0, trailingInset)
    }
}
#endif
