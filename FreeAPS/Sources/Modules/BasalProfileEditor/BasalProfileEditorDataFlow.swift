import Foundation

enum BasalProfileEditor {
    enum Config {}

    class Item: Identifiable, Hashable, Equatable {
        let id = UUID()
        var rateIndex = 0
        var timeIndex = 0
        /// The stored rate is not one a schedule may have: `rateIndex` is the lowest offered rate instead.
        var rateReplaced: Bool

        init(rateIndex: Int, timeIndex: Int, rateReplaced: Bool = false) {
            self.rateIndex = rateIndex
            self.timeIndex = timeIndex
            self.rateReplaced = rateReplaced
        }

        static func == (lhs: Item, rhs: Item) -> Bool {
            lhs.timeIndex == rhs.timeIndex
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(timeIndex)
        }
    }
}

protocol BasalProfileEditorProvider: Provider {}
