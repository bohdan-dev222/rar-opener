import AppKit

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

let usage = """
    Usage: rar-opener extract [--password-stdin] <archive.rar>
           rar-opener register    make Finder aware of the app
    """

let arguments = CommandLine.arguments.dropFirst()
switch arguments.first {
case "register":
    let status = LSRegisterURL(Bundle.main.bundleURL as CFURL, true)
    if status != noErr { fail("Could not register \(Bundle.main.bundlePath): \(status)") }

case "extract":
    var rest = arguments.dropFirst()
    var password: String?
    if rest.first == "--password-stdin" {
        rest = rest.dropFirst()
        password = readLine()
    }
    guard rest.count == 1, let path = rest.first else { fail(usage, code: 64) }
    do {
        print(try Extractor(opening: URL(fileURLWithPath: path)).extract(password: password).path)
    } catch ExtractError.needPassword {
        fail(L("password.title"), code: 2)
    } catch ExtractError.wrongPassword {
        fail(L("password.wrong"), code: 3)
    } catch ExtractError.destinationNotWritable {
        fail(L("error.folder"))
    } catch ExtractError.failed(let message) {
        fail(message)
    } catch {
        fail(error.localizedDescription)
    }

case "help", "--help", "-h":
    print(usage)

default:
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    app.mainMenu = makeMenu()
    app.run()
}
