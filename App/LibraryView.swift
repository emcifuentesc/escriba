import SwiftUI

struct LibraryView: View {
    static let windowID = "library"

    var body: some View {
        ContentUnavailableView(
            "No Transcripts",
            systemImage: "text.document",
            description: Text("Transcripts you create will appear here.")
        )
        .frame(minWidth: 600, minHeight: 400)
    }
}
