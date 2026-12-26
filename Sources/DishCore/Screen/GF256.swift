// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// GF(2^8) arithmetic with primitive polynomial `x^8 + x^4 + x^3 + x^2 + 1` (`0x11D`)
/// for the Cauchy Reed-Solomon parity defined in `satellite/docs/contract.md`.
package enum GF256 {
    package static let primitivePolynomial = 0x11D

    private static let tables: (exp: [UInt8], log: [UInt8]) = buildTables()
    private static let mulTable: [UInt8] = buildMulTable(exp: tables.exp, log: tables.log)

    @inlinable
    package static func mul(_ lhs: UInt8, _ rhs: UInt8) -> UInt8 {
        mulTable[(Int(lhs) << 8) | Int(rhs)]
    }

    package static func inv(_ value: UInt8) -> UInt8 {
        precondition(value != 0, "zero has no inverse in GF(2^8)")
        return tables.exp[255 - Int(tables.log[Int(value)])]
    }

    /// Cauchy matrix coefficient `inverse((255 - row) XOR position)`.
    package static func parityCoefficient(row: Int, position: Int) -> UInt8 {
        precondition(row >= 0 && row < 255 && position >= 0 && position < 256)
        let denominator = UInt8((255 - row) ^ position)
        return inv(denominator)
    }

    /// Compute one parity row over a block's data shards (short trailing shard is zero-padded).
    package static func parityRow(dataShards: [[UInt8]], shardSize: Int, row: Int) -> [UInt8] {
        precondition(row >= 0 && row <= 255 - dataShards.count, "parity row out of range for block size")
        var out = [UInt8](repeating: 0, count: shardSize)
        for (position, shard) in dataShards.enumerated() {
            let coefficient = parityCoefficient(row: row, position: position)
            mulAdd(coefficient: coefficient, source: shard, into: &out)
        }
        return out
    }

    /// `dst[i] ^= mul(coefficient, src[i])` for `i in 0 ..< min(source.count, destination.count)`.
    package static func mulAdd(coefficient: UInt8, source: [UInt8], into destination: inout [UInt8]) {
        guard coefficient != 0 else { return }
        let count = min(source.count, destination.count)
        let rowOffset = Int(coefficient) << 8
        mulTable.withUnsafeBufferPointer { table in
            source.withUnsafeBufferPointer { src in
                destination.withUnsafeMutableBufferPointer { dst in
                    for i in 0 ..< count {
                        dst[i] ^= table[rowOffset | Int(src[i])]
                    }
                }
            }
        }
    }

    /// In-place scale `target[i] = mul(scale, target[i])`.
    package static func scale(by factor: UInt8, target: inout [UInt8]) {
        guard factor != 1 else { return }
        let rowOffset = Int(factor) << 8
        mulTable.withUnsafeBufferPointer { table in
            target.withUnsafeMutableBufferPointer { dst in
                for i in 0 ..< dst.count {
                    dst[i] = table[rowOffset | Int(dst[i])]
                }
            }
        }
    }

    private static func buildTables() -> (exp: [UInt8], log: [UInt8]) {
        var exp = [UInt8](repeating: 0, count: 510)
        var log = [UInt8](repeating: 0, count: 256)
        var value = 1
        for power in 0 ..< 255 {
            exp[power] = UInt8(value)
            log[value] = UInt8(power)
            value <<= 1
            if (value & 0x100) != 0 {
                value ^= primitivePolynomial
            }
        }
        for power in 255 ..< 510 {
            exp[power] = exp[power - 255]
        }
        return (exp, log)
    }

    private static func buildMulTable(exp: [UInt8], log: [UInt8]) -> [UInt8] {
        var table = [UInt8](repeating: 0, count: 256 * 256)
        for lhs in 1 ..< 256 {
            let logLhs = Int(log[lhs])
            let base = lhs << 8
            for rhs in 1 ..< 256 {
                table[base | rhs] = exp[logLhs + Int(log[rhs])]
            }
        }
        return table
    }
}

/// Errors returned by `ShardRebuild.rebuildBlock`.
package enum ShardRebuildError: Error, Equatable {
    case insufficientShards
    case singularMatrix
}

/// Rebuilds a Reed-Solomon block from any `k` data/parity shards over GF(2^8).
package enum ShardRebuild {

    /// Rebuilds all `blockSize` data shards (each padded to `shardSize`; the
    /// caller trims the frame's last shard to `frameBytes`).
    package static func rebuildBlock(
        blockSize: Int,
        shardSize: Int,
        dataHave: [Int: [UInt8]],
        parityHave: [Int: [UInt8]]
    ) throws -> [[UInt8]] {
        let missing = (0 ..< blockSize).filter { dataHave[$0] == nil }
        let padded = padPresentShards(dataHave, shardSize: shardSize)
        if missing.isEmpty {
            return (0 ..< blockSize).map { padded[$0] ?? [UInt8](repeating: 0, count: shardSize) }
        }
        let rows = Array(parityHave.keys.sorted().prefix(missing.count))
        guard rows.count == missing.count else { throw ShardRebuildError.insufficientShards }
        var rhs = buildRhs(rows: rows, parityHave: parityHave, paddedData: padded, shardSize: shardSize)
        var matrix = buildCauchyMatrix(rows: rows, missing: missing)
        try solveLinearSystem(matrix: &matrix, rhs: &rhs)
        var rebuilt = padded
        for (index, position) in missing.enumerated() {
            rebuilt[position] = rhs[index]
        }
        return (0 ..< blockSize).map { rebuilt[$0] ?? [UInt8](repeating: 0, count: shardSize) }
    }

    private static func padPresentShards(_ dataHave: [Int: [UInt8]], shardSize: Int) -> [Int: [UInt8]] {
        var padded: [Int: [UInt8]] = [:]
        padded.reserveCapacity(dataHave.count)
        for (position, shard) in dataHave {
            if shard.count == shardSize {
                padded[position] = shard
            } else {
                var full = [UInt8](repeating: 0, count: shardSize)
                let copyCount = min(shard.count, shardSize)
                full.replaceSubrange(0 ..< copyCount, with: shard.prefix(copyCount))
                padded[position] = full
            }
        }
        return padded
    }

    private static func buildRhs(
        rows: [Int],
        parityHave: [Int: [UInt8]],
        paddedData: [Int: [UInt8]],
        shardSize: Int
    ) -> [[UInt8]] {
        rows.map { row in
            var acc = parityHave[row] ?? [UInt8](repeating: 0, count: shardSize)
            if acc.count < shardSize {
                acc.append(contentsOf: repeatElement(0, count: shardSize - acc.count))
            }
            for (position, shard) in paddedData {
                let coeff = GF256.parityCoefficient(row: row, position: position)
                GF256.mulAdd(coefficient: coeff, source: shard, into: &acc)
            }
            return acc
        }
    }

    private static func buildCauchyMatrix(rows: [Int], missing: [Int]) -> [[UInt8]] {
        rows.map { row in
            missing.map { position in
                GF256.parityCoefficient(row: row, position: position)
            }
        }
    }

    private static func solveLinearSystem(matrix: inout [[UInt8]], rhs: inout [[UInt8]]) throws {
        let size = matrix.count
        for column in 0 ..< size {
            guard let pivot = (column ..< size).first(where: { matrix[$0][column] != 0 }) else {
                throw ShardRebuildError.singularMatrix
            }
            if pivot != column {
                matrix.swapAt(column, pivot)
                rhs.swapAt(column, pivot)
            }
            let scale = GF256.inv(matrix[column][column])
            GF256.scale(by: scale, target: &matrix[column])
            GF256.scale(by: scale, target: &rhs[column])
            eliminateColumn(column, matrix: &matrix, rhs: &rhs)
        }
    }

    private static func eliminateColumn(_ column: Int, matrix: inout [[UInt8]], rhs: inout [[UInt8]]) {
        let pivotMatrixRow = matrix[column]
        let pivotRhsRow = rhs[column]
        for row in 0 ..< matrix.count where row != column {
            let factor = matrix[row][column]
            guard factor != 0 else { continue }
            GF256.mulAdd(coefficient: factor, source: pivotMatrixRow, into: &matrix[row])
            GF256.mulAdd(coefficient: factor, source: pivotRhsRow, into: &rhs[row])
        }
    }
}
