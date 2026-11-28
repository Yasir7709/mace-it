import Foundation
import CoreML

/// Asks Core ML where each operation of the Unet would run (Neural Engine, GPU or
/// CPU) using MLComputePlan (iOS 17.4+). This is the reliable way to see whether a
/// model really uses the Neural Engine or falls back to the CPU.
///
/// It compiles a plan for the Unet, which takes a little while and some memory,
/// so it only runs when the person taps the button in Settings.
enum ComputePlanCheck {

    struct Report {
        var modelName: String
        var neuralEngine: Int
        var gpu: Int
        var cpu: Int

        var total: Int { neuralEngine + gpu + cpu }

        func percent(_ n: Int) -> Int {
            guard total > 0 else { return 0 }
            return Int((Double(n) / Double(total) * 100).rounded())
        }

        var summary: String {
            return "\(modelName): Neural Engine \(percent(neuralEngine))% · GPU \(percent(gpu))% · CPU \(percent(cpu))% of \(total) operations"
        }
    }

    /// Checks Unet.mlmodelc (or both Unet chunks) inside a Core ML model folder.
    static func run(modelFolder: URL, compute: CoreMLCompute) async -> String {
        let folder = ModelImporter.findCoreMLFolder(in: modelFolder) ?? modelFolder
        var parts: [String] = []
        for name in ["Unet.mlmodelc", "UnetChunk1.mlmodelc", "UnetChunk2.mlmodelc"] {
            let url = folder.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) {
                parts.append(name)
            }
        }
        if parts.isEmpty { return "No Unet found in this model." }
        if parts.contains("Unet.mlmodelc") { parts = ["Unet.mlmodelc"] }

        var lines: [String] = []
        for name in parts {
            do {
                let report = try await analyze(url: folder.appendingPathComponent(name), compute: compute)
                lines.append(report.summary)
            } catch {
                lines.append("\(name): couldn't check (\(error.localizedDescription))")
            }
        }
        lines.append("Requested: \(compute.displayName)")
        return lines.joined(separator: "\n")
    }

    static func analyze(url: URL, compute: CoreMLCompute) async throws -> Report {
        let config = MLModelConfiguration()
        config.computeUnits = CoreMLEngine.computeUnits(compute)
        let plan = try await MLComputePlan.load(contentsOf: url, configuration: config)

        var ne = 0, gpu = 0, cpu = 0
        func visit(_ block: MLModelStructure.Program.Block) {
            for operation in block.operations {
                if let usage = plan.deviceUsage(for: operation) {
                    switch usage.preferred {
                    case .neuralEngine: ne += 1
                    case .gpu: gpu += 1
                    case .cpu: cpu += 1
                    @unknown default: cpu += 1
                    }
                }
                for inner in operation.blocks {
                    visit(inner)
                }
            }
        }

        switch plan.modelStructure {
        case .program(let program):
            for (_, function) in program.functions {
                visit(function.block)
            }
        default:
            break
        }
        return Report(modelName: url.deletingPathExtension().lastPathComponent, neuralEngine: ne, gpu: gpu, cpu: cpu)
    }
}
