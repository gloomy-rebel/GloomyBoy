/// ARM instruction classes, decoded from bits 27-20 and 7-4 into a 4096-entry table.
enum ARMOp: UInt8 {
    case dataProcessing, multiply, multiplyLong, swap, halfwordTransfer
    case mrs, msr, branchExchange, singleTransfer, blockTransfer, branch, swi, undefined
}

let armDecodeTable: [ARMOp] = (0..<4096).map { index -> ARMOp in
    let hi = index >> 4        // bits 27-20
    let lo = index & 0xF       // bits 7-4
    if hi == 0x12 && lo == 0x1 { return .branchExchange }
    if hi & 0xFC == 0x00 && lo == 0x9 { return .multiply }
    if hi & 0xF8 == 0x08 && lo == 0x9 { return .multiplyLong }
    if hi & 0xFB == 0x10 && lo == 0x9 { return .swap }
    if hi & 0xE0 == 0x00 && lo & 0x9 == 0x9 && lo != 0x9 { return .halfwordTransfer }
    if hi & 0xFB == 0x10 && lo == 0x0 { return .mrs }
    if hi & 0xFB == 0x12 && lo == 0x0 { return .msr }
    if hi & 0xFB == 0x32 { return .msr }
    if hi & 0xC0 == 0x00 {
        // Register-shifted operands need bit 7 clear; anything else left here is undefined.
        if hi & 0x20 == 0 && lo & 0x9 == 0x9 { return .undefined }
        return .dataProcessing
    }
    if hi & 0xE0 == 0x60 && lo & 0x1 == 0x1 { return .undefined }
    if hi & 0xC0 == 0x40 { return .singleTransfer }
    if hi & 0xE0 == 0x80 { return .blockTransfer }
    if hi & 0xE0 == 0xA0 { return .branch }
    if hi & 0xF0 == 0xF0 { return .swi }
    return .undefined
}

extension CPU {
    @inline(__always)
    func executeARM(_ op: UInt32) {
        let index = Int(((op >> 16) & 0xFF0) | ((op >> 4) & 0xF))
        switch armDecodeTable[index] {
        case .dataProcessing: armDataProcessing(op)
        case .multiply: armMultiply(op)
        case .multiplyLong: armMultiplyLong(op)
        case .swap: armSwap(op)
        case .halfwordTransfer: armHalfwordTransfer(op)
        case .mrs: armMRS(op)
        case .msr: armMSR(op)
        case .branchExchange: armBranchExchange(op)
        case .singleTransfer: armSingleTransfer(op)
        case .blockTransfer: armBlockTransfer(op)
        case .branch: armBranch(op)
        case .swi: softwareInterrupt((op >> 16) & 0xFF)
        case .undefined: undefinedInstruction()
        }
    }

    private func armDataProcessing(_ op: UInt32) {
        let opcode = (op >> 21) & 0xF
        let s = op & (1 << 20) != 0
        let rn = Int((op >> 16) & 0xF)
        let rd = Int((op >> 12) & 0xF)
        var a = r[rn]
        var carry = c
        let b: UInt32

        if op & (1 << 25) != 0 {
            let rot = ((op >> 8) & 0xF) * 2
            let imm = op & 0xFF
            if rot == 0 {
                b = imm
            } else {
                b = (imm &>> rot) | (imm &<< (32 - rot))
                carry = b >> 31 != 0
            }
        } else {
            let rm = Int(op & 0xF)
            let type = (op >> 5) & 3
            if op & 0x10 != 0 {
                // Register-specified shift: one extra cycle, and the PC reads 4 further ahead.
                idle()
                var m = r[rm]
                if rm == 15 { m &+= 4 }
                if rn == 15 { a &+= 4 }
                b = shiftRegister(m, type: type, amount: r[Int((op >> 8) & 0xF)] & 0xFF, carry: &carry)
            } else {
                b = shiftImmediate(r[rm], type: type, amount: (op >> 7) & 0x1F, carry: &carry)
            }
        }

        let result: UInt32
        let logicalFlags: Bool
        switch opcode {
        case 0x0: result = a & b; logicalFlags = true
        case 0x1: result = a ^ b; logicalFlags = true
        case 0x2: result = sub(a, b, carry: true, setFlags: s); logicalFlags = false
        case 0x3: result = sub(b, a, carry: true, setFlags: s); logicalFlags = false
        case 0x4: result = add(a, b, carry: false, setFlags: s); logicalFlags = false
        case 0x5: result = add(a, b, carry: c, setFlags: s); logicalFlags = false
        case 0x6: result = sub(a, b, carry: c, setFlags: s); logicalFlags = false
        case 0x7: result = sub(b, a, carry: c, setFlags: s); logicalFlags = false
        case 0x8, 0x9, 0xA, 0xB:
            // Test ops never write a register. With Rd = 15 they still copy SPSR to CPSR
            // (a mode change) but do not flush the pipeline.
            switch opcode {
            case 0x8: setNZ(a & b); c = carry
            case 0x9: setNZ(a ^ b); c = carry
            case 0xA: _ = sub(a, b, carry: true, setFlags: true)
            default: _ = add(a, b, carry: false, setFlags: true)
            }
            if rd == 15 { setCPSR(spsr) }
            return
        case 0xC: result = a | b; logicalFlags = true
        case 0xD: result = b; logicalFlags = true
        case 0xE: result = a & ~b; logicalFlags = true
        default: result = ~b; logicalFlags = true
        }

        if s && logicalFlags {
            setNZ(result)
            c = carry
        }
        if rd == 15 {
            if s { setCPSR(spsr) }
            writePC(result)
        } else {
            r[rd] = result
        }
    }

    private func armMultiply(_ op: UInt32) {
        let rd = Int((op >> 16) & 0xF)
        let rn = Int((op >> 12) & 0xF)
        let rs = r[Int((op >> 8) & 0xF)]
        let rm = r[Int(op & 0xF)]
        var result = rm &* rs
        var cycles = multiplyCycles(rs, signed: true)
        if op & (1 << 21) != 0 {
            result &+= r[rn]
            cycles += 1
        }
        r[rd] = result
        if op & (1 << 20) != 0 { setNZ(result) }
        idle(cycles)
    }

    private func armMultiplyLong(_ op: UInt32) {
        let rdHi = Int((op >> 16) & 0xF)
        let rdLo = Int((op >> 12) & 0xF)
        let rs = r[Int((op >> 8) & 0xF)]
        let rm = r[Int(op & 0xF)]
        let signed = op & (1 << 22) != 0
        var result: UInt64
        if signed {
            result = UInt64(bitPattern: Int64(Int32(bitPattern: rm)) &* Int64(Int32(bitPattern: rs)))
        } else {
            result = UInt64(rm) &* UInt64(rs)
        }
        var cycles = multiplyCycles(rs, signed: signed) + 1
        if op & (1 << 21) != 0 {
            result &+= UInt64(r[rdHi]) << 32 | UInt64(r[rdLo])
            cycles += 1
        }
        r[rdLo] = UInt32(truncatingIfNeeded: result)
        r[rdHi] = UInt32(truncatingIfNeeded: result >> 32)
        if op & (1 << 20) != 0 {
            n = result >> 63 != 0
            z = result == 0
        }
        idle(cycles)
    }

    private func armSwap(_ op: UInt32) {
        let rn = Int((op >> 16) & 0xF)
        let rd = Int((op >> 12) & 0xF)
        let rm = Int(op & 0xF)
        let addr = r[rn]
        let source = r[rm]
        if op & (1 << 22) != 0 {
            let old = bus.read8(addr)
            bus.write8(addr, UInt8(truncatingIfNeeded: source))
            r[rd] = UInt32(old)
        } else {
            let rot = (addr & 3) * 8
            let raw = bus.read32(addr)
            let old = (raw &>> rot) | (raw &<< ((32 - rot) & 31))
            bus.write32(addr, source)
            r[rd] = old
        }
        idle()
    }

    private func armHalfwordTransfer(_ op: UInt32) {
        let pre = op & (1 << 24) != 0
        let up = op & (1 << 23) != 0
        let writeBack = op & (1 << 21) != 0
        let load = op & (1 << 20) != 0
        let rn = Int((op >> 16) & 0xF)
        let rd = Int((op >> 12) & 0xF)
        let offset = op & (1 << 22) != 0 ? ((op >> 4) & 0xF0) | (op & 0xF) : r[Int(op & 0xF)]
        let base = r[rn]
        let offsetAddress = up ? base &+ offset : base &- offset
        let addr = pre ? offsetAddress : base
        let kind = (op >> 5) & 3

        if load {
            let value: UInt32
            switch kind {
            case 1:
                let h = UInt32(bus.read16(addr))
                value = addr & 1 != 0 ? (h >> 8) | (h << 24) : h
            case 2:
                value = UInt32(bitPattern: Int32(Int8(bitPattern: bus.read8(addr))))
            default:
                if addr & 1 != 0 {
                    value = UInt32(bitPattern: Int32(Int8(bitPattern: bus.read8(addr))))
                } else {
                    value = UInt32(bitPattern: Int32(Int16(bitPattern: bus.read16(addr))))
                }
            }
            idle()
            if (!pre || writeBack) && rn != 15 { r[rn] = offsetAddress }
            if rd == 15 { writePC(value) } else { r[rd] = value }
        } else if kind == 1 {
            var value = r[rd]
            if rd == 15 { value &+= 4 }
            bus.write16(addr, UInt16(truncatingIfNeeded: value))
            if (!pre || writeBack) && rn != 15 { r[rn] = offsetAddress }
        }
    }

    private func armMRS(_ op: UInt32) {
        r[Int((op >> 12) & 0xF)] = op & (1 << 22) != 0 ? spsr : cpsr
    }

    private func armMSR(_ op: UInt32) {
        let value: UInt32
        if op & (1 << 25) != 0 {
            let rot = ((op >> 8) & 0xF) * 2
            let imm = op & 0xFF
            value = rot == 0 ? imm : (imm &>> rot) | (imm &<< (32 - rot))
        } else {
            value = r[Int(op & 0xF)]
        }
        var mask: UInt32 = 0
        if op & (1 << 19) != 0 { mask |= 0xFF00_0000 }
        if op & (1 << 18) != 0 { mask |= 0x00FF_0000 }
        if op & (1 << 17) != 0 { mask |= 0x0000_FF00 }
        if op & (1 << 16) != 0 { mask |= 0x0000_00FF }

        if op & (1 << 22) != 0 {
            spsr = (spsr & ~mask) | (value & mask)
        } else {
            if mode == CPUMode.user.rawValue { mask &= 0xFF00_0000 }
            // MSR cannot change the Thumb bit.
            mask &= ~0x20
            setCPSR((cpsr & ~mask) | (value & mask))
        }
    }

    private func armBranchExchange(_ op: UInt32) {
        let target = r[Int(op & 0xF)]
        thumb = target & 1 != 0
        writePC(target)
    }

    private func armSingleTransfer(_ op: UInt32) {
        let pre = op & (1 << 24) != 0
        let up = op & (1 << 23) != 0
        let byte = op & (1 << 22) != 0
        let writeBack = op & (1 << 21) != 0
        let load = op & (1 << 20) != 0
        let rn = Int((op >> 16) & 0xF)
        let rd = Int((op >> 12) & 0xF)

        let offset: UInt32
        if op & (1 << 25) == 0 {
            offset = op & 0xFFF
        } else {
            var carry = c
            offset = shiftImmediate(r[Int(op & 0xF)], type: (op >> 5) & 3, amount: (op >> 7) & 0x1F, carry: &carry)
        }
        let base = r[rn]
        let offsetAddress = up ? base &+ offset : base &- offset
        let addr = pre ? offsetAddress : base

        if load {
            let value: UInt32
            if byte {
                value = UInt32(bus.read8(addr))
            } else {
                let raw = bus.read32(addr)
                let rot = (addr & 3) * 8
                value = rot == 0 ? raw : (raw &>> rot) | (raw &<< (32 - rot))
            }
            idle()
            if (!pre || writeBack) && rn != 15 { r[rn] = offsetAddress }
            if rd == 15 { writePC(value) } else { r[rd] = value }
        } else {
            var value = r[rd]
            if rd == 15 { value &+= 4 }
            if byte { bus.write8(addr, UInt8(truncatingIfNeeded: value)) } else { bus.write32(addr, value) }
            if (!pre || writeBack) && rn != 15 { r[rn] = offsetAddress }
        }
    }

    private func armBlockTransfer(_ op: UInt32) {
        let pre = op & (1 << 24) != 0
        let up = op & (1 << 23) != 0
        let sBit = op & (1 << 22) != 0
        let writeBack = op & (1 << 21) != 0
        let load = op & (1 << 20) != 0
        let rn = Int((op >> 16) & 0xF)
        var list = op & 0xFFFF
        let base = r[rn]

        var count = UInt32(list.nonzeroBitCount)
        if list == 0 {
            // ARMv4 quirk: an empty list transfers R15 and moves the base by 0x40.
            list = 0x8000
            count = 16
        }
        let size = count * 4
        let newBase: UInt32
        var addr: UInt32
        if up {
            newBase = base &+ size
            addr = pre ? base &+ 4 : base
        } else {
            newBase = base &- size
            addr = pre ? newBase : newBase &+ 4
        }

        let userBank = sBit && !(load && list & 0x8000 != 0)

        if load {
            if writeBack { r[rn] = newBase }
            for i in 0..<16 where list & (1 << i) != 0 {
                let value = bus.read32(addr)
                if i == 15 {
                    if sBit { setCPSR(spsr) }
                    writePC(value)
                } else if userBank {
                    setUserReg(i, value)
                } else {
                    r[i] = value
                }
                addr &+= 4
            }
            idle()
        } else {
            var first = true
            for i in 0..<16 where list & (1 << i) != 0 {
                var value = userBank ? userReg(i) : r[i]
                if i == 15 {
                    value = r[15] &+ 4
                } else if i == rn && writeBack && !first {
                    value = newBase
                }
                bus.write32(addr, value)
                first = false
                addr &+= 4
            }
            if writeBack { r[rn] = newBase }
        }
    }

    private func armBranch(_ op: UInt32) {
        let offset = UInt32(bitPattern: (Int32(bitPattern: op << 8) >> 6))
        if op & (1 << 24) != 0 { r[14] = r[15] &- 4 }
        writePC(r[15] &+ offset)
    }
}
