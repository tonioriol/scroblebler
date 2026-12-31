import SwiftUI

struct PasswordInputSheet: View {
    @Binding var password: String
    let username: String
    let error: String?
    let onSubmit: () -> Void
    let onSkip: () -> Void
    
    var body: some View {
        VStack(spacing: 20) {
            Text("Enable Scrobble Deletion")
                .font(.headline)
            
            VStack(alignment: .leading, spacing: 8) {
                Text("To enable undo functionality for Last.fm, please enter your password:")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.leading)
                
                Text("Username: \(username)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                
                VStack(alignment: .leading, spacing: 4) {
                    Text("Password (Cmd+V to paste):")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    
                    PasswordInputField(text: $password)
                        .frame(width: 280, height: 30)
                }
                
                if let error {
                    Text("\(error) Your plays are still sent to Last.fm.")
                        .font(.caption)
                        .foregroundColor(.red)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("You can skip this and add it later. Your plays are sent to Last.fm either way.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            
            HStack(spacing: 12) {
                Button("Skip") {
                    onSkip()
                }
                .keyboardShortcut(.cancelAction)
                
                Button("Enable") {
                    onSubmit()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(40)
        .frame(width: 350)
    }
}
