#if !BANANA_PUBLIC
import Foundation

enum MailRowHeight {

    static func scaled(_ base: CGFloat, standard: CGFloat, current: CGFloat) -> CGFloat {
        guard standard > 0, current > standard else { return base }
        return (base * current / standard).rounded()
    }
}

#endif
