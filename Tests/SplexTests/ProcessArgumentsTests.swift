import XCTest
@testable import Splex

final class ProcessArgumentsTests: XCTestCase {
    func testRecognizesInterpreters() {
        for program in ["zsh", "-zsh", "/bin/bash", "sh", "env", "/usr/bin/env", "node", "bun", "deno", "ruby", "perl",
                        "python", "python3", "python3.12", "/Library/Developer/CommandLineTools/Library/Frameworks/Python3.framework/Versions/3.9/Resources/Python.app/Contents/MacOS/Python"] {
            XCTAssertTrue(ProcessArguments.isInterpreter(program), program)
        }
        for program in ["make", "xcodebuild", "npm", "./Scripts/dev.sh", "pythonista", "claude"] {
            XCTAssertFalse(ProcessArguments.isInterpreter(program), program)
        }
    }
}
