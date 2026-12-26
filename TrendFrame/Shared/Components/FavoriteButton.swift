import SwiftUI

/// The templates someone marked with a heart, by id. They stay on the iPhone.
struct Favorites: DynamicProperty {
    @AppStorage("tf.favorites") private var names = ""
    var ids: [String] { names.split(separator: ",").map(String.init) }

    func has(_ id: String) -> Bool { ids.contains(id) }
    func toggle(_ id: String) { names = (has(id) ? ids.filter { $0 != id } : ids + [id]).joined(separator: ",") }
}

struct FavoriteButton: View {
    let id: String
    var color = Color.brass
    private let favorites = Favorites()

    var body: some View {
        Button { favorites.toggle(id) } label: {
            Image(systemName: favorites.has(id) ? "heart.fill" : "heart")
                .font(.body.weight(.semibold)).foregroundStyle(color)
                .frame(width: 44, height: 44).contentShape(.rect)
        }
        .accessibilityLabel("Favorite")
        .accessibilityAddTraits(favorites.has(id) ? .isSelected : [])
    }
}
