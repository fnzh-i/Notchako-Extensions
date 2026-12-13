import Accelerate
import Foundation

/// Cosine similarity of two embeddings. Inputs are normalised again defensively, so a
/// slightly drifted stored vector cannot inflate the score. Anything malformed
/// (empty, different lengths, non-finite, zero length) scores -1: least similar.
struct CosineMatcher: FaceMatchingProvider {
    static let identifier = "cosine-v1"
    var identifier: String { Self.identifier }

    func similarity(_ a: [Float], _ b: [Float]) -> Float {
        guard !a.isEmpty, a.count == b.count,
              let a = try? VectorMath.l2Normalized(a), let b = try? VectorMath.l2Normalized(b) else { return -1 }
        let dot = vDSP.dot(a, b)
        return dot.isFinite ? min(1, max(-1, dot)) : -1
    }
}

/// Small numeric helpers shared by the Core ML providers.
enum VectorMath {
    enum Failure: Error, Equatable { case empty, nonFinite, zeroNorm }

    static func l2Normalized(_ vector: [Float]) throws -> [Float] {
        guard !vector.isEmpty else { throw Failure.empty }
        guard vector.allSatisfy(\.isFinite) else { throw Failure.nonFinite }
        let norm = sqrt(vDSP.sumOfSquares(vector))
        guard norm.isFinite, norm > 1e-12 else { throw Failure.zeroNorm }
        return vDSP.divide(vector, norm)
    }

    /// Numerically stable softmax (subtracts the max before exponentiating).
    static func softmax(_ logits: [Float]) throws -> [Float] {
        guard !logits.isEmpty else { throw Failure.empty }
        guard logits.allSatisfy(\.isFinite) else { throw Failure.nonFinite }
        let shifted = vDSP.add(-vDSP.maximum(logits), logits)
        let exponentials = vForce.exp(shifted)
        return vDSP.divide(exponentials, vDSP.sum(exponentials))
    }

    /// True when the values already look like probabilities (each in [0,1], sum ≈ 1).
    static func isProbabilityDistribution(_ values: [Float]) -> Bool {
        guard !values.isEmpty, values.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 }) else { return false }
        return abs(vDSP.sum(values) - 1) < 1e-3
    }

    /// Probability of `index` from a classifier head. One output is treated as a
    /// probability when it already lies in [0,1], otherwise as a logit (sigmoid).
    /// Several outputs are used as-is when they sum to 1, otherwise softmaxed.
    static func classProbability(_ outputs: [Float], index: Int) throws -> Float {
        guard !outputs.isEmpty else { throw Failure.empty }
        guard outputs.allSatisfy(\.isFinite) else { throw Failure.nonFinite }
        if outputs.count == 1 {
            guard index == 0 else { throw ModelRuntimeError.classIndexOutOfRange }
            let value = outputs[0]
            return (0...1).contains(value) ? value : 1 / (1 + exp(-value))
        }
        guard outputs.indices.contains(index) else { throw ModelRuntimeError.classIndexOutOfRange }
        let probabilities = isProbabilityDistribution(outputs) ? outputs : try softmax(outputs)
        return min(1, max(0, probabilities[index]))
    }
}
