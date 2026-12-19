import ArgumentParser
import Foundation
import VoxMDConfig
import VoxMDPlatform

struct Secret: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Keep API keys in the Keychain (macOS) or the Secret Service (Linux) instead of the environment.",
        discussion: """
            Store a key with `voxmd secret set <name>`, then name it in the config: llm.api_key_secret = "<name>" \
            (or whisper.remote_api_key_secret). An environment variable named by api_key_env still takes precedence. \
            Keys are never printed or logged.
            """,
        subcommands: [Set.self, Delete.self, Status.self]
    )

    struct NameOption: ParsableArguments {
        @Argument(help: "The name the config refers to, e.g. \"llm\".")
        var name: String

        func validate() throws {
            guard SecretName.isValid(name) else { throw ValidationError(SecretError.invalidName(name).description) }
        }
    }

    struct Set: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Store a key. It is read from the terminal without echo, or from a pipe."
        )
        @OptionGroup var target: NameOption

        func run() throws {
            guard let value = Self.readSecret(prompt: "Key for \"\(target.name)\" (input is hidden): "), !value.isEmpty else {
                throw ValidationError("No key was given.")
            }
            do {
                try PlatformSecretStore.current().save(value, named: target.name)
            } catch {
                throw ValidationError("\(error)")
            }
            print("Stored \"\(target.name)\". Use it with: api_key_secret = \"\(target.name)\" in the [llm] section of the config.")
        }

        /// A line from a pipe as it is, or one typed on a terminal with echo switched off.
        private static func readSecret(prompt: String) -> String? {
            guard isatty(STDIN_FILENO) != 0 else {
                return readLine(strippingNewline: true)?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            FileHandle.standardError.write(Data(prompt.utf8))
            var saved = termios()
            tcgetattr(STDIN_FILENO, &saved)
            var silent = saved
            silent.c_lflag &= ~tcflag_t(ECHO)
            tcsetattr(STDIN_FILENO, TCSAFLUSH, &silent)
            defer {
                tcsetattr(STDIN_FILENO, TCSAFLUSH, &saved)
                FileHandle.standardError.write(Data("\n".utf8))
            }
            return readLine(strippingNewline: true)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    struct Delete: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Remove a stored key.")
        @OptionGroup var target: NameOption

        func run() throws {
            do {
                if try PlatformSecretStore.current().remove(named: target.name) {
                    print("Removed \"\(target.name)\".")
                } else {
                    print("Nothing was stored as \"\(target.name)\".")
                }
            } catch {
                throw ValidationError("\(error)")
            }
        }
    }

    struct Status: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Say whether a key is stored, without showing it.")
        @OptionGroup var target: NameOption

        func run() throws {
            do {
                if try PlatformSecretStore.current().secret(named: target.name) != nil {
                    print("\"\(target.name)\" is stored.")
                } else {
                    print("\"\(target.name)\" is not stored.")
                    throw ExitCode.failure
                }
            } catch let code as ExitCode {
                throw code
            } catch {
                throw ValidationError("\(error)")
            }
        }
    }
}
