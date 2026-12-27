// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CDishSimd
import Foundation

/// GF(2^8) arithmetic with primitive polynomial `x^8 + x^4 + x^3 + x^2 + 1` (`0x11D`)
/// for the Cauchy Reed-Solomon parity defined in `satellite/docs/contract.md`.
/// Hot vector multiply-add and scale operations dispatch through `CDishSimd`
/// (ARM64 NEON `vqtbl1q_u8` 4x unrolled / x86-64 SSSE3) with zero allocations.
package enum GF256 {
    package static let primitivePolynomial = 0x11D

    private static let tables: (exp: [UInt8], log: [UInt8]) = buildTables()

    @inlinable
    package static func mul(_ lhs: UInt8, _ rhs: UInt8) -> UInt8 {
        if lhs == 0 || rhs == 0 {
            return 0
        }
        return tables.exp[Int(tables.log[Int(lhs)]) + Int(tables.log[Int(rhs)])]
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

    /// Clean-room Luigi Rizzo / RFC 5510 systematic Vandermonde parity matrix
    /// over GF(2^8) (`0x11D`, generator `2`), returning row-major `parityShards × dataShards`
    /// parity coefficients used by Sunshine / Apollo / Wolf video & audio FEC.
    package static func vandermondeParityMatrix(dataShards: Int, parityShards: Int) -> [UInt8] {
        var parity = [UInt8](repeating: 0, count: max(0, dataShards * parityShards))
        var scratch: [UInt8] = []
        fillVandermondeParityMatrix(dataShards: dataShards, parityShards: parityShards, into: &parity, scratch: &scratch)
        return parity
    }

    /// Zero-steady-state-allocation builder for the systematic Vandermonde
    /// parity matrix `P = A_bottom · A_top^{-1}` (`parityShards × dataShards`).
    package static func fillVandermondeParityMatrix(
        dataShards: Int,
        parityShards: Int,
        into parityMatrix: inout [UInt8],
        scratch: inout [UInt8]
    ) {
        guard dataShards > 0, parityShards > 0, dataShards + parityShards <= 256 else { return }
        let parityLen = dataShards * parityShards
        if parityMatrix.count < parityLen {
            parityMatrix = [UInt8](repeating: 0, count: parityLen)
        }
        let scratchNeeded = 2 * dataShards * dataShards
        if scratch.count < scratchNeeded {
            scratch = [UInt8](repeating: 0, count: scratchNeeded)
        }
        populateVandermondeTopAndIdentity(dataCount: dataShards, scratch: &scratch)
        invertTopInPlace(dataCount: dataShards, scratch: &scratch)
        multiplyVandermondeBottom(dataCount: dataShards, parityCount: parityShards, scratch: scratch, into: &parityMatrix)
    }

    private static func vandermondeEntry(row: Int, col: Int) -> UInt8 {
        if row == 0 {
            return col == 0 ? 1 : 0
        }
        return tables.exp[((row - 1) * col) % 255]
    }

    private static func populateVandermondeTopAndIdentity(dataCount: Int, scratch: inout [UInt8]) {
        let invOffset = dataCount * dataCount
        for rowIdx in 0 ..< dataCount {
            for colIdx in 0 ..< dataCount {
                scratch[rowIdx * dataCount + colIdx] = vandermondeEntry(row: rowIdx, col: colIdx)
                scratch[invOffset + rowIdx * dataCount + colIdx] = (rowIdx == colIdx) ? 1 : 0
            }
        }
    }

    private static func invertTopInPlace(dataCount: Int, scratch: inout [UInt8]) {
        let invOffset = dataCount * dataCount
        for col in 0 ..< dataCount {
            var pivot = col
            while pivot < dataCount, scratch[pivot * dataCount + col] == 0 {
                pivot += 1
            }
            guard pivot < dataCount else { return }
            if pivot != col {
                swapSquareRows(dim: dataCount, base: 0, rowA: col, rowB: pivot, buffer: &scratch)
                swapSquareRows(dim: dataCount, base: invOffset, rowA: col, rowB: pivot, buffer: &scratch)
            }
            let factor = inv(scratch[col * dataCount + col])
            if factor != 1 {
                for idx in 0 ..< dataCount {
                    scratch[col * dataCount + idx] = mul(scratch[col * dataCount + idx], factor)
                    scratch[invOffset + col * dataCount + idx] = mul(scratch[invOffset + col * dataCount + idx], factor)
                }
            }
            for rowIdx in 0 ..< dataCount where rowIdx != col {
                let elim = scratch[rowIdx * dataCount + col]
                guard elim != 0 else { continue }
                for idx in 0 ..< dataCount {
                    scratch[rowIdx * dataCount + idx] ^= mul(elim, scratch[col * dataCount + idx])
                    scratch[invOffset + rowIdx * dataCount + idx] ^= mul(elim, scratch[invOffset + col * dataCount + idx])
                }
            }
        }
    }

    private static func swapSquareRows(dim: Int, base: Int, rowA: Int, rowB: Int, buffer: inout [UInt8]) {
        let offA = base + rowA * dim
        let offB = base + rowB * dim
        for idx in 0 ..< dim {
            buffer.swapAt(offA + idx, offB + idx)
        }
    }

    private static func multiplyVandermondeBottom(
        dataCount: Int,
        parityCount: Int,
        scratch: [UInt8],
        into parityMatrix: inout [UInt8]
    ) {
        let invOffset = dataCount * dataCount
        for parityIdx in 0 ..< parityCount {
            let vdmRow = dataCount + parityIdx
            for colIdx in 0 ..< dataCount {
                var acc: UInt8 = 0
                for inner in 0 ..< dataCount {
                    acc ^= mul(vandermondeEntry(row: vdmRow, col: inner), scratch[invOffset + inner * dataCount + colIdx])
                }
                parityMatrix[parityIdx * dataCount + colIdx] = acc
            }
        }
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

    /// Zero-allocation SIMD `dst[i] ^= mul(coefficient, src[i])` over raw byte pointers.
    package static func mulAdd(
        coefficient: UInt8,
        source: UnsafePointer<UInt8>,
        destination: UnsafeMutablePointer<UInt8>,
        count: Int
    ) {
        guard coefficient != 0, count > 0 else { return }
        dish_gf256_muladd(coefficient, source, destination, count)
    }

    /// Zero-allocation SIMD `dst[i] = mul(factor, dst[i])` over a raw byte pointer.
    package static func scale(by factor: UInt8, destination: UnsafeMutablePointer<UInt8>, count: Int) {
        guard factor != 1, count > 0 else { return }
        dish_gf256_scale(factor, destination, count)
    }

    /// `dst[i] ^= mul(coefficient, src[i])` for `i in 0 ..< min(source.count, destination.count)`.
    package static func mulAdd(coefficient: UInt8, source: [UInt8], into destination: inout [UInt8]) {
        guard coefficient != 0 else { return }
        let count = min(source.count, destination.count)
        guard count > 0 else { return }
        source.withUnsafeBufferPointer { src in
            destination.withUnsafeMutableBufferPointer { dst in
                guard let srcBase = src.baseAddress, let dstBase = dst.baseAddress else { return }
                dish_gf256_muladd(coefficient, srcBase, dstBase, count)
            }
        }
    }

    /// In-place scale `target[i] = mul(scale, target[i])`.
    package static func scale(by factor: UInt8, target: inout [UInt8]) {
        guard factor != 1, !target.isEmpty else { return }
        let count = target.count
        target.withUnsafeMutableBufferPointer { dst in
            guard let dstBase = dst.baseAddress else { return }
            dish_gf256_scale(factor, dstBase, count)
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
}

/// Errors returned by `ShardRebuild.rebuildBlock`.
package enum ShardRebuildError: Error, Equatable {
    case insufficientShards
    case singularMatrix
}

/// Reusable zero-steady-state-allocation Cauchy RS recovery workspace owned by
/// `FrameSlab` (or Moonlight video/audio reassemblers) on `ThreadRole.mediaReceive`.
package struct ReedSolomonScratch: Sendable {
    var missing: [Int] = []
    var parityRows: [Int] = []
    var paritySlotIdx: [Int] = []
    var matrix: [UInt8] = []
    var rhsSlab: [UInt8] = []

    package init() {
        missing.reserveCapacity(64)
        parityRows.reserveCapacity(64)
        paritySlotIdx.reserveCapacity(64)
        matrix.reserveCapacity(64 * 64)
        rhsSlab.reserveCapacity(64 * 1500)
    }

    mutating func prepare(order: Int, shardSize: Int) {
        let matrixCount = order * order
        if matrix.count < matrixCount {
            matrix = [UInt8](repeating: 0, count: matrixCount)
        }
        let rhsCount = order * shardSize
        if rhsSlab.count < rhsCount {
            rhsSlab = [UInt8](repeating: 0, count: rhsCount)
        }
    }

    /// Solves the populated `order × order` Cauchy system in place without
    /// triggering class-property exclusivity conflicts on `matrix`/`rhsSlab`.
    package mutating func solveInPlace(order: Int, shardSize: Int) throws {
        try ShardRebuild.solveFlatInPlace(order: order, shardSize: shardSize, matrix: &matrix, rhsSlab: &rhsSlab)
    }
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

    /// Zero-steady-state-allocation in-place Cauchy RS solver over contiguous
    /// flat buffers using SIMD `CDishSimd` multiply-add and scale.
    package static func solveFlatInPlace(
        order: Int,
        shardSize: Int,
        matrix: inout [UInt8],
        rhsSlab: inout [UInt8]
    ) throws {
        guard order > 0 else { return }
        for column in 0 ..< order {
            var pivot = -1
            var scan = column
            while scan < order {
                if matrix[scan * order + column] != 0 {
                    pivot = scan
                    break
                }
                scan += 1
            }
            guard pivot >= 0 else { throw ShardRebuildError.singularMatrix }
            if pivot != column {
                swapMatrixRows(order: order, firstRow: column, secondRow: pivot, matrix: &matrix)
                swapRhsRows(shardSize: shardSize, firstRow: column, secondRow: pivot, rhsSlab: &rhsSlab)
            }
            let scale = GF256.inv(matrix[column * order + column])
            scaleFlatRow(row: column, stride: order, factor: scale, buffer: &matrix)
            scaleFlatRow(row: column, stride: shardSize, factor: scale, buffer: &rhsSlab)
            eliminateFlatColumn(column, order: order, shardSize: shardSize, matrix: &matrix, rhsSlab: &rhsSlab)
        }
    }

    private static func swapMatrixRows(order: Int, firstRow: Int, secondRow: Int, matrix: inout [UInt8]) {
        let baseA = firstRow * order
        let baseB = secondRow * order
        var col = 0
        while col < order {
            let tmp = matrix[baseA + col]
            matrix[baseA + col] = matrix[baseB + col]
            matrix[baseB + col] = tmp
            col += 1
        }
    }

    private static func swapRhsRows(shardSize: Int, firstRow: Int, secondRow: Int, rhsSlab: inout [UInt8]) {
        let baseA = firstRow * shardSize
        let baseB = secondRow * shardSize
        var idx = 0
        while idx < shardSize {
            let tmp = rhsSlab[baseA + idx]
            rhsSlab[baseA + idx] = rhsSlab[baseB + idx]
            rhsSlab[baseB + idx] = tmp
            idx += 1
        }
    }

    private static func scaleFlatRow(row: Int, stride: Int, factor: UInt8, buffer: inout [UInt8]) {
        guard factor != 1, stride > 0 else { return }
        let offset = row * stride
        buffer.withUnsafeMutableBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            dish_gf256_scale(factor, base.advanced(by: offset), stride)
        }
    }

    private static func eliminateFlatColumn(
        _ column: Int,
        order: Int,
        shardSize: Int,
        matrix: inout [UInt8],
        rhsSlab: inout [UInt8]
    ) {
        let pivotMatOff = column * order
        let pivotRhsOff = column * shardSize
        for row in 0 ..< order where row != column {
            let factor = matrix[row * order + column]
            guard factor != 0 else { continue }
            let rowMatOff = row * order
            let rowRhsOff = row * shardSize
            matrix.withUnsafeMutableBufferPointer { ptr in
                guard let base = ptr.baseAddress else { return }
                dish_gf256_muladd(factor, base.advanced(by: pivotMatOff), base.advanced(by: rowMatOff), order)
            }
            rhsSlab.withUnsafeMutableBufferPointer { ptr in
                guard let base = ptr.baseAddress else { return }
                dish_gf256_muladd(factor, base.advanced(by: pivotRhsOff), base.advanced(by: rowRhsOff), shardSize)
            }
        }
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
