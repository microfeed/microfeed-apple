import SwiftUI

enum Brand {
    private static let solidBlue = UIColor(red: 0.03, green: 0.50, blue: 0.68, alpha: 1)
    static let blue = Color(uiColor: solidBlue)
    static let tintColor = UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: 0.40, green: 0.77, blue: 0.93, alpha: 1)
        }
        return solidBlue
    }
    static let tint = Color(uiColor: tintColor)
    static let sky = Color(red: 0.10, green: 0.68, blue: 0.91)
    static let background = Color(uiColor: .systemGroupedBackground)
    static let surface = Color(uiColor: .secondarySystemGroupedBackground)
    static let ink = Color.primary
}

struct BrandMark: View {
    var size: CGFloat = 50
    var body: some View {
        Image("MicrofeedMark").resizable().scaledToFit().frame(width: size, height: size).accessibilityLabel("microfeed")
    }
}

struct ChannelImage: View {
    let data: Data?
    var size: CGFloat = 26
    var body: some View {
        Group {
            if let data, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: size * 0.22))
            } else { BrandMark(size: size) }
        }.accessibilityHidden(true)
    }
}

struct EmptyPanel: View {
    let symbol: String
    let title: String
    let message: String
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 38, weight: .light)).foregroundStyle(Brand.tint).padding(22).background(Brand.sky.opacity(0.09), in: RoundedRectangle(cornerRadius: 26))
            Text(title).font(.title3.weight(.semibold))
            Text(message).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 300)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(28)
    }
}
