// Fails unless cohere-metal's Bundle.module finds the .metal sources its engine compiles at runtime.
// Usage: swift check-kernels.swift <Escriba.app>
import Foundation

let app = URL(fileURLWithPath: CommandLine.arguments[1])
let bundleURL = app.appending(path: "Contents/Resources/cohere-metal_CohereMetal.bundle")
guard let bundle = Bundle(url: bundleURL) else {
    print("error: \(bundleURL.path) is not a bundle")
    exit(1)
}
var missing = false
for kernel in ["Kernels", "Alignment", "Compact"] {
    if let url = bundle.url(forResource: kernel, withExtension: "metal") {
        print(url.path)
    } else {
        print("error: \(kernel).metal is missing from the bundle")
        missing = true
    }
}
exit(missing ? 1 : 0)
