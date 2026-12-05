/// Thumb instruction formats, decoded from bits 15-6 into a 1024-entry table.
enum ThumbOp: UInt8 {
    case shiftImmediate, addSubtract, immediateOps, alu, hiRegister, pcRelativeLoad
    case loadStoreRegister, loadStoreSigned, loadStoreImmediate, loadStoreHalfword
    case spRelative, loadAddress, adjustSP, pushPop, multiple
    case conditionalBranch, swi, branch, longBranchHigh, longBranchLow, undefined
}

let thumbDecodeTable: [ThumbOp] = (0..<1024).map { index -> ThumbOp in
    let op = index << 6
    switch op >> 13 {
    case 0b000: return (op >> 11) & 3 == 3 ? .addSubtract : .shiftImmediate
    case 0b001: return .immediateOps
    case 0b010:
        if op >> 10 == 0b010000 { return .alu }
        if op >> 10 == 0b010001 { return .hiRegister }
        if op >> 11 == 0b01001 { return .pcRelativeLoad }
        return op & (1 << 9) == 0 ? .loadStoreRegister : .loadStoreSigned
    case 0b011: return .loadStoreImmediate
    case 0b100: return op & (1 << 12) == 0 ? .loadStoreHalfword : .spRelative
    case 0b101:
        if op & (1 << 12) == 0 { return .loadAddress }
        if op >> 8 == 0b1011_0000 { return .adjustSP }
        if (op >> 9) & 3 == 0b10 { return .pushPop }
        return .undefined
    case 0b110:
        if op & (1 << 12) == 0 { return .multiple }
        let cond = (op >> 8) & 0xF
        if cond == 0xF { return .swi }
        if cond == 0xE { return .undefined }
        return .conditionalBranch
    default:
        switch (op >> 11) & 3 {
        case 0: return .branch
        case 2: return .longBranchHigh
        case 3: return .longBranchLow
        default: return .undefined
        }
    }
}

extension CPU {
    @inline(__always)
    func executeThumb(_ op16: UInt16) {
        let op = UInt32(op16)
        switch thumbDecodeTable[Int(op >> 6)] {
        case .shiftImmediate: thumbShiftImmediate(op)
        case .addSubtract: thumbAddSubtract(op)
        case .immediateOps: thumbImmediate(op)
        case .alu: thumbALU(op)
        case .hiRegister: thumbHiRegister(op)
        case .pcRelativeLoad:
            let addr = (r[15] & ~2) &+ (op & 0xFF) * 4
            r[Int((op >> 8) & 7)] = bus.read32(addr)
            idle()
        case .loadStoreRegister: thumbLoadStoreRegister(op)
        case .loadStoreSigned: thumbLoadStoreSigned(op)
        case .loadStoreImmediate: thumbLoadStoreImmediate(op)
        case .loadStoreHalfword: thumbLoadStoreHalfword(op)
        case .spRelative:
            let rd = Int((op >> 8) & 7)
            let addr = r[13] &+ (op & 0xFF) * 4
            if op & (1 << 11) != 0 {
                r[rd] = loadWordRotated(addr)
                idle()
            } else {
                bus.write32(addr, r[rd])
            }
        case .loadAddress:
            let base = op & (1 << 11) != 0 ? r[13] : (r[15] & ~2)
            r[Int((op >> 8) & 7)] = base &+ (op & 0xFF) * 4
        case .adjustSP:
            let imm = (op & 0x7F) * 4
            r[13] = op & 0x80 != 0 ? r[13] &- imm : r[13] &+ imm
        case .pushPop: thumbPushPop(op)
        case .multiple: thumbMultiple(op)
        case .conditionalBranch:
            if conditionPassed((op >> 8) & 0xF) {
                let offset = UInt32(bitPattern: Int32(Int8(truncatingIfNeeded: op)) << 1)
                writePC(r[15] &+ offset)
            }
        case .swi: softwareInterrupt(op & 0xFF)
        case .branch:
            let offset = UInt32(bitPattern: (Int32(bitPattern: op << 21) >> 20))
            writePC(r[15] &+ offset)
        case .longBranchHigh:
            let offset = UInt32(bitPattern: (Int32(bitPattern: op << 21) >> 9))
            r[14] = r[15] &+ offset
        case .longBranchLow:
            let next = (r[15] &- 2) | 1
            writePC(r[14] &+ (op & 0x7FF) << 1)
            r[14] = next
        case .undefined: undefinedInstruction()
        }
    }

    @inline(__always) private func loadWordRotated(_ addr: UInt32) -> UInt32 {
        let raw = bus.read32(addr)
        let rot = (addr & 3) * 8
        return rot == 0 ? raw : (raw &>> rot) | (raw &<< (32 - rot))
    }

    private func thumbShiftImmediate(_ op: UInt32) {
        let rd = Int(op & 7)
        var carry = c
        let result = shiftImmediate(r[Int((op >> 3) & 7)], type: (op >> 11) & 3, amount: (op >> 6) & 0x1F, carry: &carry)
        r[rd] = result
        setNZ(result)
        c = carry
    }

    private func thumbAddSubtract(_ op: UInt32) {
        let rd = Int(op & 7)
        let a = r[Int((op >> 3) & 7)]
        let field = (op >> 6) & 7
        let b = op & (1 << 10) != 0 ? field : r[Int(field)]
        r[rd] = op & (1 << 9) != 0 ? sub(a, b, carry: true, setFlags: true) : add(a, b, carry: false, setFlags: true)
    }

    private func thumbImmediate(_ op: UInt32) {
        let rd = Int((op >> 8) & 7)
        let imm = op & 0xFF
        switch (op >> 11) & 3 {
        case 0: r[rd] = imm; setNZ(imm)
        case 1: _ = sub(r[rd], imm, carry: true, setFlags: true)
        case 2: r[rd] = add(r[rd], imm, carry: false, setFlags: true)
        default: r[rd] = sub(r[rd], imm, carry: true, setFlags: true)
        }
    }

    private func thumbALU(_ op: UInt32) {
        let rd = Int(op & 7)
        let s = r[Int((op >> 3) & 7)]
        let d = r[rd]
        switch (op >> 6) & 0xF {
        case 0x0: let x = d & s; r[rd] = x; setNZ(x)
        case 0x1: let x = d ^ s; r[rd] = x; setNZ(x)
        case 0x2, 0x3, 0x4, 0x7:
            let sel = (op >> 6) & 0xF
            var carry = c
            let x = shiftRegister(d, type: sel == 7 ? 3 : sel - 2, amount: s & 0xFF, carry: &carry)
            r[rd] = x; setNZ(x); c = carry
            idle()
        case 0x5: r[rd] = add(d, s, carry: c, setFlags: true)
        case 0x6: r[rd] = sub(d, s, carry: c, setFlags: true)
        case 0x8: setNZ(d & s)
        case 0x9: r[rd] = sub(0, s, carry: true, setFlags: true)
        case 0xA: _ = sub(d, s, carry: true, setFlags: true)
        case 0xB: _ = add(d, s, carry: false, setFlags: true)
        case 0xC: let x = d | s; r[rd] = x; setNZ(x)
        case 0xD:
            let x = d &* s; r[rd] = x; setNZ(x)
            idle(multiplyCycles(d, signed: true))
        case 0xE: let x = d & ~s; r[rd] = x; setNZ(x)
        default: let x = ~s; r[rd] = x; setNZ(x)
        }
    }

    private func thumbHiRegister(_ op: UInt32) {
        let rd = Int(op & 7) | (op & 0x80 != 0 ? 8 : 0)
        let rs = Int((op >> 3) & 7) | (op & 0x40 != 0 ? 8 : 0)
        let value = r[rs]
        switch (op >> 8) & 3 {
        case 0:
            let x = r[rd] &+ value
            if rd == 15 { writePC(x) } else { r[rd] = x }
        case 1:
            _ = sub(r[rd], value, carry: true, setFlags: true)
        case 2:
            if rd == 15 { writePC(value) } else { r[rd] = value }
        default:
            thumb = value & 1 != 0
            writePC(value)
        }
    }

    private func thumbLoadStoreRegister(_ op: UInt32) {
        let rd = Int(op & 7)
        let addr = r[Int((op >> 3) & 7)] &+ r[Int((op >> 6) & 7)]
        switch (op >> 10) & 3 {
        case 0: bus.write32(addr, r[rd])
        case 1: bus.write8(addr, UInt8(truncatingIfNeeded: r[rd]))
        case 2: r[rd] = loadWordRotated(addr); idle()
        default: r[rd] = UInt32(bus.read8(addr)); idle()
        }
    }

    private func thumbLoadStoreSigned(_ op: UInt32) {
        let rd = Int(op & 7)
        let addr = r[Int((op >> 3) & 7)] &+ r[Int((op >> 6) & 7)]
        switch (op >> 10) & 3 {
        case 0:
            bus.write16(addr, UInt16(truncatingIfNeeded: r[rd]))
        case 1:
            r[rd] = UInt32(bitPattern: Int32(Int8(bitPattern: bus.read8(addr)))); idle()
        case 2:
            let h = UInt32(bus.read16(addr))
            r[rd] = addr & 1 != 0 ? (h >> 8) | (h << 24) : h; idle()
        default:
            if addr & 1 != 0 {
                r[rd] = UInt32(bitPattern: Int32(Int8(bitPattern: bus.read8(addr))))
            } else {
                r[rd] = UInt32(bitPattern: Int32(Int16(bitPattern: bus.read16(addr))))
            }
            idle()
        }
    }

    private func thumbLoadStoreImmediate(_ op: UInt32) {
        let rd = Int(op & 7)
        let base = r[Int((op >> 3) & 7)]
        let offset = (op >> 6) & 0x1F
        let byte = op & (1 << 12) != 0
        let addr = byte ? base &+ offset : base &+ offset * 4
        if op & (1 << 11) != 0 {
            r[rd] = byte ? UInt32(bus.read8(addr)) : loadWordRotated(addr)
            idle()
        } else if byte {
            bus.write8(addr, UInt8(truncatingIfNeeded: r[rd]))
        } else {
            bus.write32(addr, r[rd])
        }
    }

    private func thumbLoadStoreHalfword(_ op: UInt32) {
        let rd = Int(op & 7)
        let addr = r[Int((op >> 3) & 7)] &+ ((op >> 6) & 0x1F) * 2
        if op & (1 << 11) != 0 {
            let h = UInt32(bus.read16(addr))
            r[rd] = addr & 1 != 0 ? (h >> 8) | (h << 24) : h
            idle()
        } else {
            bus.write16(addr, UInt16(truncatingIfNeeded: r[rd]))
        }
    }

    private func thumbPushPop(_ op: UInt32) {
        let list = op & 0xFF
        let extra = op & (1 << 8) != 0 // LR on push, PC on pop
        if op & (1 << 11) == 0 {
            if list == 0 && !extra {
                r[13] &-= 0x40
                bus.write32(r[13], r[15] &+ 2)
                return
            }
            let count = UInt32(list.nonzeroBitCount) + (extra ? 1 : 0)
            var addr = r[13] &- count * 4
            r[13] = addr
            for i in 0..<8 where list & (1 << i) != 0 {
                bus.write32(addr, r[i]); addr &+= 4
            }
            if extra { bus.write32(addr, r[14]) }
        } else {
            var addr = r[13]
            if list == 0 && !extra {
                writePC(bus.read32(addr))
                r[13] = addr &+ 0x40
                return
            }
            for i in 0..<8 where list & (1 << i) != 0 {
                r[i] = bus.read32(addr); addr &+= 4
            }
            if extra {
                let pc = bus.read32(addr); addr &+= 4
                r[13] = addr
                writePC(pc)
            } else {
                r[13] = addr
            }
            idle()
        }
    }

    private func thumbMultiple(_ op: UInt32) {
        let rb = Int((op >> 8) & 7)
        let list = op & 0xFF
        var addr = r[rb]
        if list == 0 {
            if op & (1 << 11) != 0 {
                writePC(bus.read32(addr))
            } else {
                bus.write32(addr, r[15] &+ 2)
            }
            r[rb] = addr &+ 0x40
            return
        }
        let final = addr &+ UInt32(list.nonzeroBitCount) * 4
        if op & (1 << 11) != 0 {
            for i in 0..<8 where list & (1 << i) != 0 {
                r[i] = bus.read32(addr); addr &+= 4
            }
            if list & (1 << rb) == 0 { r[rb] = final }
            idle()
        } else {
            var first = true
            for i in 0..<8 where list & (1 << i) != 0 {
                let value = (i == rb && !first) ? final : r[i]
                bus.write32(addr, value)
                addr &+= 4
                first = false
            }
            r[rb] = final
        }
    }
}
