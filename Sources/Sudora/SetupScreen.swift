import SwiftUI
import SudoraCore

private struct ServerFields: View {
    let title: String
    @Binding var server: Server

    var body: some View {
        LabeledContent(title) {
            HStack {
                TextField("Server", text: $server.host, prompt: Text("mail.example.com")).labelsHidden()
                TextField("Port", value: $server.port, format: .number.grouping(.never)).labelsHidden().frame(width: 60)
                Picker("Security", selection: $server.security) {
                    Text("TLS").tag(Security.tls)
                    Text("STARTTLS").tag(Security.startTLS)
                    if server.isLocal { Text("None").tag(Security.none) }
                }
                .labelsHidden().frame(width: 110)
            }
        }
    }
}

@MainActor
struct SetupScreen: View {
    @ObservedObject var mail: MailStore
    @State private var name = NSFullUserName()
    @State private var email = ""
    @State private var user = ""
    @State private var password = ""
    @State private var incoming = Server(host: "", port: 993, security: .tls)
    @State private var outgoing = Server(host: "", port: 465, security: .tls)
    @State private var showServers = false
    @State private var working = ""
    @State private var problem: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(mail.settings == nil ? "Add your mail account" : "Change sign-in or servers").font(.largeTitle.bold())
                Text("Your password stays in the Mac’s Keychain. Your mail stays on this Mac and your mail server.")
                    .foregroundStyle(.secondary)
                Form {
                    TextField("Your name", text: $name)
                    TextField("Email address", text: $email).textContentType(.emailAddress).disabled(mail.settings != nil)
                    SecureField("Password", text: $password).textContentType(.password)
                    if showServers {
                        TextField("User name", text: $user, prompt: Text(email))
                        ServerFields(title: "Incoming (IMAP)", server: $incoming)
                        ServerFields(title: "Outgoing (SMTP)", server: $outgoing)
                    }
                }
                .disabled(!working.isEmpty)
                if let problem { Text(problem).foregroundStyle(Color.rose).textSelection(.enabled) }
                if Stage.current == .reading {
                    Label("This version only reads mail. It can’t change or send anything.", systemImage: "eye").foregroundStyle(.secondary)
                } else if Stage.current == .testing {
                    Label("This test version sends only to your own test addresses, and archives or deletes only mail you sent yourself.",
                          systemImage: "checkmark.shield").foregroundStyle(.secondary)
                }
                HStack(spacing: 12) {
                    if mail.settings == nil {
                        Button("Look around with sample mail") { mail.openSample() }
                    } else {
                        Button("Cancel") { mail.cancelSignIn() }.keyboardShortcut(.cancelAction)
                    }
                    Spacer()
                    if !working.isEmpty { ProgressView().controlSize(.small); Text(working).foregroundStyle(.secondary) }
                    if !showServers { Button("Enter servers…") { showServers = true } }
                    Button("Sign in", action: signIn)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!working.isEmpty || !Address(email: email).isValid || password.isEmpty)
                }
            }
            .padding(36)
            .frame(width: 640)
            .background(.white, in: RoundedRectangle(cornerRadius: 24))
            .padding(40)
            .frame(maxWidth: .infinity)
        }
        .background(Color.paleTurquoise)
        .onAppear {
            guard let saved = mail.settings else { return }
            (name, email, user, incoming, outgoing) = (saved.name, saved.email, saved.user, saved.incoming, saved.outgoing)
            showServers = true
        }
    }

    private func signIn() {
        problem = nil
        Task {
            if incoming.host.isEmpty || outgoing.host.isEmpty {
                working = "Finding your mail servers…"
                let found = await AccountSettings.find(email: email)
                if incoming.host.isEmpty, let server = found.incoming { incoming = server }
                if outgoing.host.isEmpty, let server = found.outgoing { outgoing = server }
                showServers = true
                if incoming.host.isEmpty || outgoing.host.isEmpty {
                    problem = "Sudora couldn’t find your mail servers. Enter them as your mail provider lists them."
                    working = ""
                    return
                }
            }
            working = "Signing in…"
            let settings = AccountSettings(name: name, email: email, user: user.isEmpty ? email : user,
                                           incoming: incoming, outgoing: outgoing)
            do { try await mail.signIn(settings, password: password); password = "" } catch { problem = error.localizedDescription }
            working = ""
        }
    }
}
