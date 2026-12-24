import SwiftUI

struct CarbsView: View {
    @EnvironmentObject var state: WatchStateModel

    // Selected nutrient
    enum Selection: String {
        case carbs
        case protein
        case fat
    }

    @State var selection: Selection = .carbs
    @State var carbAmount = 0.0
    @State var fatAmount = 0.0
    @State var proteinAmount = 0.0
    @State var colorOfselection: Color = .darkerGray

    /// −/+ grow with the text size up to the watch's default control height, and give way to the amount on a
    /// narrow screen
    @ScaledMetric(relativeTo: .body) private var stepSize: CGFloat = 36
    private let stepLimits: ClosedRange<CGFloat> = 26 ... 44

    var numberFormatter: NumberFormatter {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimum = 0
        formatter.maximum = (state.maxCOB ?? 120) as NSNumber
        formatter.maximumFractionDigits = 0
        formatter.allowsFloats = false
        return formatter
    }

    var body: some View {
        VStack(spacing: 4) {
            row(.carbs, emoji: "🥨", amount: $carbAmount, maximum: Double(state.maxCOB ?? 120), color: .white)
            if state.displayFatAndProteinOnWatch {
                Spacer(minLength: 0)
                row(.fat, emoji: "🧀", amount: $fatAmount, maximum: 240, color: .loopYellow)
                Spacer(minLength: 0)
                row(.protein, emoji: "🍗", amount: $proteinAmount, maximum: 240, color: .red)
            }
            saveButton
        }
        .scenePadding(.horizontal)
    }

    /// The selected row has −/+ and takes the crown; tapping another row selects it.
    private func row(
        _ entry: Selection,
        emoji: String,
        amount: Binding<Double>,
        maximum: Double,
        color: Color
    ) -> some View {
        let isSelected = selection == entry
        return HStack(spacing: 2) {
            if isSelected {
                stepButton("minus") { amount.wrappedValue = max(amount.wrappedValue - 5, 0) }
            }
            Spacer(minLength: 0)
            Text(emoji)
                .layoutPriority(1)
            Text(numberFormatter.string(from: amount.wrappedValue as NSNumber)! + " g")
                .font(isSelected ? .title2 : .title3)
                .foregroundStyle(color)
                .layoutPriority(1)
                .focusable(isSelected)
                .digitalCrownRotation(
                    amount,
                    from: 0,
                    through: maximum,
                    by: 1,
                    sensitivity: .medium,
                    isContinuous: false,
                    isHapticFeedbackEnabled: true
                )
            Spacer(minLength: 0)
            if isSelected {
                stepButton("plus") { amount.wrappedValue = min(amount.wrappedValue + 5, maximum) }
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .contentShape(Rectangle())
        .onTapGesture {
            select(entry: entry)
        }
        .background(isSelected && state.displayFatAndProteinOnWatch ? colorOfselection : .black)
    }

    private func stepButton(_ systemImage: String, action: @escaping () -> Void) -> some View {
        Button {
            WKInterfaceDevice.current().play(.click)
            action()
        } label: {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.blue)
                .frame(
                    minWidth: stepLimits.lowerBound,
                    maxWidth: min(stepSize, stepLimits.upperBound),
                    minHeight: stepLimits.lowerBound,
                    maxHeight: min(stepSize, stepLimits.upperBound)
                )
                .background(Color.blue.opacity(0.2), in: Capsule())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var saveButton: some View {
        Button {
            WKInterfaceDevice.current().play(.click)
            // Get amount from displayed string
            let amountCarbs = Int(numberFormatter.string(from: carbAmount as NSNumber)!) ?? Int(carbAmount.rounded())
            let amountFat = Int(numberFormatter.string(from: fatAmount as NSNumber)!) ?? Int(fatAmount.rounded())
            let amountProtein = Int(numberFormatter.string(from: proteinAmount as NSNumber)!) ??
                Int(proteinAmount.rounded())
            state.addMeal(amountCarbs, fat: amountFat, protein: amountProtein)
        } label: {
            Text("Save")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(.blue)
        .disabled(carbAmount <= 0 && fatAmount <= 0 && proteinAmount <= 0)
        .frame(maxHeight: .infinity, alignment: .bottom)
    }

    private func select(entry: Selection) {
        selection = entry
    }
}

struct CarbsView_Previews: PreviewProvider {
    static var previews: some View {
        let state = WatchStateModel()
        state.carbsRequired = 120
        return Group {
            CarbsView()
            CarbsView().previewDevice("Apple Watch Series 5 - 40mm")
            CarbsView().previewDevice("Apple Watch Series 3 - 38mm")
        }
        .environmentObject(state)
    }
}
