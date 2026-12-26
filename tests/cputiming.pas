program cputiming;

{$mode objfpc}{$H+}{$R-}{$Q-}

uses SysUtils, m68k;

type
  TRamBus = class(TM68kBus)
  public
    Mem: array[0..65535] of Byte;
    function Read8(Addr: LongWord; Sup: Boolean): Byte; override;
    function Read16(Addr: LongWord; Sup: Boolean): Word; override;
    procedure Write8(Addr: LongWord; Value: Byte; Sup: Boolean); override;
    procedure Write16(Addr: LongWord; Value: Word; Sup: Boolean); override;
  end;

  TTimingLog = class
    Base: QWord;
    Count: Integer;
    Events: array[0..63] of TM68kCycleEvent;
    procedure Log(Cpu: TM68000; const Event: TM68kCycleEvent);
  end;

var
  Bus: TRamBus;
  Cpu: TM68000;
  Timing: TTimingLog;
  Section: string;
  Checks, Failures: Integer;

function TRamBus.Read8(Addr: LongWord; Sup: Boolean): Byte;
begin
  Result := Mem[Addr and $FFFF];
end;

function TRamBus.Read16(Addr: LongWord; Sup: Boolean): Word;
begin
  Result := (Word(Read8(Addr, Sup)) shl 8) or Read8(Addr + 1, Sup);
end;

procedure TRamBus.Write8(Addr: LongWord; Value: Byte; Sup: Boolean);
begin
  Mem[Addr and $FFFF] := Value;
end;

procedure TRamBus.Write16(Addr: LongWord; Value: Word; Sup: Boolean);
begin
  Write8(Addr, Value shr 8, Sup);
  Write8(Addr + 1, Byte(Value), Sup);
end;

procedure TTimingLog.Log(Cpu: TM68000; const Event: TM68kCycleEvent);
begin
  if Count >= Length(Events) then Exit;
  Events[Count] := Event;
  Events[Count].StartCycle := Event.StartCycle - Base;
  Inc(Count);
end;

procedure Check(Cond: Boolean; const What: string);
begin
  Inc(Checks);
  if not Cond then
  begin
    WriteLn('FAIL: ', Section, ': ', What);
    Inc(Failures);
  end;
end;

procedure W16(Addr: LongWord; V: Word);
begin
  Bus.Write16(Addr, V, True);
end;

procedure W32(Addr: LongWord; V: LongWord);
begin
  W16(Addr, V shr 16);
  W16(Addr + 2, Word(V));
end;

procedure Prepare(Op: Word);
var
  I: Integer;
begin
  FillChar(Bus.Mem, SizeOf(Bus.Mem), 0);
  W16($1000, Op);
  W16($1002, $4E71);
  W16($1004, $4E71);
  W16($1006, $4E71);
  W16($1008, $4E71);
  for I := 0 to 7 do
  begin
    Cpu.D[I] := 0;
    Cpu.A[I] := 0;
  end;
  Cpu.SRHigh := $2000;
  Cpu.SetCCR(0);
  Cpu.SetUSP($5000);
  Cpu.SetSSP($8000);
  Cpu.Stopped := False;
  Cpu.Halted := False;
  Cpu.SetPC($1000);
  Timing.Count := 0;
  Timing.Base := Cpu.TimelineCycles;
end;

procedure ExpectTotal(Timeline, Musashi: Integer);
begin
  Check(Cpu.LastTimelineCycles = Timeline,
    Format('timeline %d, expected %d', [Cpu.LastTimelineCycles, Timeline]));
  Check(Cpu.LastCycles = Musashi,
    Format('Musashi cycles %d, expected %d', [Cpu.LastCycles, Musashi]));
end;

procedure ExpectEvent(Index, Start, Cycles: Integer; BusAccess: Boolean;
  Address: LongWord; Size: Integer; IsWrite, IsProgram: Boolean);
var
  E: TM68kCycleEvent;
  OK: Boolean;
begin
  Inc(Checks);
  if (Index < 0) or (Index >= Timing.Count) then
  begin
    WriteLn('FAIL: ', Section, ': missing event ', Index);
    Inc(Failures);
    Exit;
  end;
  E := Timing.Events[Index];
  OK := (E.StartCycle = QWord(Start)) and (E.Cycles = Cycles) and
    (E.BusAccess = BusAccess) and (E.Address = Address) and
    (E.Size = Size) and (E.IsWrite = IsWrite) and (E.IsProgram = IsProgram);
  if not OK then
  begin
    WriteLn('FAIL: ', Section, ': event ', Index,
      ' got start=', E.StartCycle, ' cycles=', E.Cycles,
      ' bus=', Ord(E.BusAccess), ' addr=', HexStr(E.Address, 6),
      ' size=', E.Size, ' write=', Ord(E.IsWrite), ' program=', Ord(E.IsProgram));
    Inc(Failures);
  end;
end;

procedure ExpectCount(N: Integer);
begin
  Check(Timing.Count = N, Format('event count %d, expected %d', [Timing.Count, N]));
end;

procedure TestNOP;
begin
  Section := 'NOP final prefetch';
  Prepare($4E71);
  Cpu.Run(1);
  ExpectTotal(4, 4);
  ExpectCount(1);
  ExpectEvent(0, 0, 4, True, $1004, 2, False, True);
end;

procedure TestPredecrement;
begin
  Section := 'AND.B -(A3),D6';
  Prepare($CC23);
  Cpu.A[3] := $2001;
  Cpu.Run(1);
  ExpectTotal(10, 10);
  ExpectCount(3);
  ExpectEvent(0, 0, 2, False, 0, 0, False, False);
  ExpectEvent(1, 2, 4, True, $2000, 1, False, False);
  ExpectEvent(2, 6, 4, True, $1004, 2, False, True);
  Check(Cpu.LastInternalCycles = 2, 'predecrement internal clocks');
  Check(Cpu.LastBusCycles = 8, 'predecrement bus clocks');
end;

procedure TestBranches;
begin
  Section := 'BRA short';
  Prepare($6002);
  Cpu.Run(1);
  ExpectTotal(10, 10);
  ExpectCount(3);
  ExpectEvent(0, 0, 2, False, 0, 0, False, False);
  ExpectEvent(1, 2, 4, True, $1004, 2, False, True);
  ExpectEvent(2, 6, 4, True, $1006, 2, False, True);

  Section := 'BNE short not taken';
  Prepare($6602);
  Cpu.SetCCR(4);
  Cpu.Run(1);
  ExpectTotal(8, 8);
  ExpectCount(2);
  ExpectEvent(0, 0, 4, False, 0, 0, False, False);
  ExpectEvent(1, 4, 4, True, $1004, 2, False, True);

  Section := 'BRA word uses IRC without extension refill';
  Prepare($6000);
  W16($1002, 4);
  Cpu.Run(1);
  ExpectTotal(10, 10);
  ExpectCount(3);
  ExpectEvent(0, 0, 2, False, 0, 0, False, False);
  ExpectEvent(1, 2, 4, True, $1006, 2, False, True);
  ExpectEvent(2, 6, 4, True, $1008, 2, False, True);
end;

procedure TestMultiplyAndShift;
begin
  Section := 'MULU data-dependent internal clocks';
  Prepare($C0C1);
  Cpu.D[1] := 1;
  Cpu.Run(1);
  ExpectTotal(40, 40);
  ExpectCount(2);
  ExpectEvent(0, 0, 4, True, $1004, 2, False, True);
  ExpectEvent(1, 4, 36, False, 0, 0, False, False);

  Section := 'LSL.W #1,D0';
  Prepare($E248);
  Cpu.D[0] := 1;
  Cpu.Run(1);
  ExpectTotal(8, 8);
  ExpectCount(2);
  ExpectEvent(0, 0, 4, True, $1004, 2, False, True);
  ExpectEvent(1, 4, 4, False, 0, 0, False, False);
end;

procedure TestReadModifyWrite;
begin
  Section := 'ADD.B D0,(A0)';
  Prepare($D110);
  Cpu.A[0] := $2000;
  Cpu.D[0] := 1;
  Cpu.Run(1);
  ExpectTotal(12, 12);
  ExpectCount(3);
  ExpectEvent(0, 0, 4, True, $2000, 1, False, False);
  ExpectEvent(1, 4, 4, True, $1004, 2, False, True);
  ExpectEvent(2, 8, 4, True, $2000, 1, True, False);
end;

procedure TestMovePredecrement;
begin
  Section := 'MOVE.L D0,-(A1)';
  Prepare($2300);
  Cpu.A[1] := $2004;
  Cpu.D[0] := $11223344;
  Cpu.Run(1);
  ExpectTotal(12, 12);
  ExpectCount(3);
  ExpectEvent(0, 0, 4, True, $1004, 2, False, True);
  ExpectEvent(1, 4, 4, True, $2002, 2, True, False);
  ExpectEvent(2, 8, 4, True, $2000, 2, True, False);
  Check(Bus.Read16($2000, True) = $1122, 'MOVE.L high word');
  Check(Bus.Read16($2002, True) = $3344, 'MOVE.L low word written first');
end;

procedure TestDivide;
begin
  Section := 'DIVU timeline independent of Musashi total';
  Prepare($80C1);
  Cpu.D[0] := 100;
  Cpu.D[1] := 2;
  Cpu.Run(1);
  ExpectTotal(130, 140);
  ExpectCount(2);
  ExpectEvent(0, 0, 126, False, 0, 0, False, False);
  ExpectEvent(1, 126, 4, True, $1004, 2, False, True);
end;

procedure TestException;
begin
  Section := 'TRAP #0 exception entry';
  Prepare($4E40);
  W32(32 * 4, $3000);
  Cpu.Run(1);
  ExpectTotal(34, 34);
  ExpectCount(9);
  ExpectEvent(0, 0, 4, False, 0, 0, False, False);
  ExpectEvent(1, 4, 4, True, $7FFC, 2, True, False);
  ExpectEvent(2, 8, 4, True, $7FFE, 2, True, False);
  ExpectEvent(3, 12, 4, True, $7FFA, 2, True, False);
  ExpectEvent(4, 16, 4, True, 32 * 4, 2, False, False);
  ExpectEvent(5, 20, 4, True, 32 * 4 + 2, 2, False, False);
  ExpectEvent(6, 24, 4, True, $3000, 2, False, True);
  ExpectEvent(7, 28, 2, False, 0, 0, False, False);
  ExpectEvent(8, 30, 4, True, $3002, 2, False, True);
  Check(Cpu.PC = $3000, 'exception handler PC');
end;

begin
  Checks := 0;
  Failures := 0;
  Bus := TRamBus.Create;
  Cpu := TM68000.Create(Bus);
  Timing := TTimingLog.Create;
  Cpu.CycleHook := @Timing.Log;
  TestNOP;
  TestPredecrement;
  TestBranches;
  TestMultiplyAndShift;
  TestReadModifyWrite;
  TestMovePredecrement;
  TestDivide;
  TestException;
  Timing.Free;
  Cpu.Free;
  Bus.Free;
  if Failures = 0 then WriteLn(Format('cputiming: all %d checks passed', [Checks]))
  else
  begin
    WriteLn(Format('cputiming: %d of %d checks failed', [Failures, Checks]));
    Halt(1);
  end;
end.
