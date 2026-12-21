import SwiftUI

struct AgentIcon: View {
    let brand: AgentBrand
    let size: CGFloat
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    init(_ brand: AgentBrand, size: CGFloat = 16) {
        self.brand = brand
        self.size = size
    }

    init(_ agent: AgentKind, size: CGFloat = 16) {
        self.brand = agent.brand
        self.size = size
    }

    init(_ session: AgentSession, size: CGFloat = 16) {
        self.brand = session.brand
        self.size = size
    }

    var body: some View {
        let side = size * min(1.35, max(0.85, scale))
        Image(brand.iconAssetName)
            .renderingMode(.original)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: side, height: side)
            .accessibilityHidden(true)
    }
}
