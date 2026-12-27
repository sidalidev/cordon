import AppKit

/// The one place for sizes and colors on the Mac. Colors come from Cordon's palette (Cuivre, the
/// color of its icon), never from literals in the views.
enum Tokens {
    /// 4 pt grid.
    enum Space {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
    }

    enum Size {
        static let statusIcon: CGFloat = 18
        /// The menu bar glyph and the icon: drawn on a 24 grid, stroke 2.1, round caps and joins.
        static let glyphStroke: CGFloat = 2.1
        /// The glyph when nothing is shared.
        static let dimmed: CGFloat = 0.45
        /// The window that shows an update's progress: one line of text above a bar.
        static let updateWindowWidth: CGFloat = 340
    }
}
