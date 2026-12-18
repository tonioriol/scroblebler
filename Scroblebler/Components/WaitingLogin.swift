//
//  WaitingLogin.swift
//  Scroblebler
//
//  Created by Victor Gama on 25/11/2022.
//

import SwiftUI

struct WaitingLogin: View {
    enum Status {
        case generatingToken
        case waitingForLogin
        case finishingUp
        case failed(String)
    }
    let service: ScrobbleService
    @Binding var status: Status
    var onCancel: () -> ()
    
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 20) {
                Text("Login on \(service.displayName)")
                    .font(.headline)
                HStack(spacing: 10) {
                    switch status {
                    case .generatingToken:
                        ActivityIndicator()
                        Text("Preparing to Login...")
                    case .waitingForLogin:
                        ActivityIndicator()
                        Text("Waiting for login completion on your browser")
                    case .finishingUp:
                        ActivityIndicator()
                        Text("Finishing up...")
                    case .failed(let message):
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                        Text("Login failed: \(message)")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack {
                    Spacer()
                    if case .failed = status {
                        Button("Close") { onCancel() }
                    } else {
                        Button("Cancel") { onCancel() }
                    }
                }
            }
            .padding()
            Spacer()
        }
        .frame(minWidth: 500)
    }
}

struct WaitingLogin_Previews: PreviewProvider {
    static var previews: some View {
        WaitingLogin(service: .lastfm, status: .constant(.generatingToken), onCancel: {})
    }
}
