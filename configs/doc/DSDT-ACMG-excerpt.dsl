/*
 * Extracted from the machine DSDT (Chuwi MiniBook X, U300) with:
 *   acpica-tools: cp /sys/firmware/acpi/tables/DSDT /tmp/acpi/ && iasl -d DSDT
 * Section \_SB.PC00.I2C1.ACMG — device "Accelerometer with Angle
 * Calculation". Describes ONE ACPI device with TWO I2C resources
 * (on I2C1 and I2C3, both address 0x15) — the Linux kernel does not
 * instantiate the second resource by default. See README.md in this folder.
 */

Scope (_SB.PC00.I2C1)
{
    Name (I2CN, Zero)
    Name (I2CX, Zero)
    Name (I2CI, One)
    Method (_INI, 0, NotSerialized)  // _INI: Initialize
    {
        I2CN = SDS1 /* \SDS1 */
        I2CX = One
    }

    Device (ACMG)
    {
        Name (_ADR, Zero)  // _ADR: Address
        Name (_HID, "MDA6655")  // _HID: Hardware ID
        Name (_CID, "MDA6655")  // _CID: Compatible ID
        Name (_DDN, "Accelerometer with Angle Calculation")  // _DDN: DOS Device Name
        Name (_UID, One)  // _UID: Unique ID
        Name (_DEP, Package (0x02)  // _DEP: Dependencies
        {
            I2C1,
            I2C3
        })
        Method (_CRS, 0, NotSerialized)  // _CRS: Current Resource Settings
        {
            Name (RBUF, ResourceTemplate ()
            {
                I2cSerialBusV2 (0x0015, ControllerInitiated, 0x00061A80,
                    AddressingMode7Bit, "\\_SB.PC00.I2C1",
                    0x00, ResourceConsumer, , Exclusive,
                    )
                I2cSerialBusV2 (0x0015, ControllerInitiated, 0x00061A80,
                    AddressingMode7Bit, "\\_SB.PC00.I2C3",
                    0x00, ResourceConsumer, , Exclusive,
                    )
            })
            Return (RBUF) /* \_SB_.PC00.I2C1.ACMG._CRS.RBUF */
        }

        Method (GMTR, 0, NotSerialized)
        {
            Name (PARB, Buffer (0x18)
            {
                /* 0000 */  0x01, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00,  // ........
                /* 0008 */  0x01, 0x01, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00,  // ........
                /* 0010 */  0x00, 0xFF, 0xB9, 0xAF, 0x1E, 0x05, 0x14, 0x03   // ........
            })
            Return (PARB) /* \_SB_.PC00.I2C1.ACMG.GMTR.PARB */
        }

        Method (_STA, 0, NotSerialized)  // _STA: Status
        {
            Return (0x0F)
        }

        Method (PRIM, 0, NotSerialized)
        {
            Name (RBUF, Buffer (One)
            {
                 0x01                                             // .
            })
            Return (RBUF) /* \_SB_.PC00.I2C1.ACMG.PRIM.RBUF */
        }

        Method (LTSM, 1, NotSerialized)
        {
            If ((Arg0 == Zero))
            {
                IDX1 = 0x10
                DTA1 = Zero
                ^^^LPCB.H_EC.ECWT (Zero, RefOf (^^^LPCB.H_EC.KBCD))
                SPC0 (0x090E000C, 0x40900102)
            }
            ElseIf ((Arg0 == One))
            {
                IDX1 = 0x10
                DTA1 = 0xFF
                ^^^LPCB.H_EC.ECWT (0x03, RefOf (^^^LPCB.H_EC.KBCD))
                SPC0 (0x090E000C, 0x44000200)
            }
        }
    }
}
