{ m68k.pas - Motorola 68000 interpreter core for the Megadrive emulator.

  Core reused from the Lisa emulator with permission under its MIT licence.
  Bus timing algorithms are adapted from go-chip-m68k under its MIT licence.
  Megadrive bus integration and PaCifiST-derived BCD routines are listed in NOTICE.

  Written to the M68000 Programmer's Reference Manual (Motorola M68000PM/AD)
  and checked instruction by instruction against Musashi (see
  tests/cpuvec.pas). Only the 68000 is modeled: 68010+ opcodes raise
  illegal-instruction exceptions as on a real 68000.

  Copyright (c) 2026 telperion2025. MIT licence.
  See third_party/licenses/Lisa-MIT.txt and NOTICE. }
unit m68k;

{$mode objfpc}{$H+}{$R-}{$Q-}{$inline on}

interface

uses savestate, SysUtils, m68k_bcd;

type
  { Raised by a bus implementation for a failed access (Lisa MMU limit or
    invalid segment). The core turns it into a group 0 bus-error exception. }
  EM68kBusError = class(Exception)
  public
    Address: LongWord;
    IsWrite: Boolean;
    constructor Create(AAddress: LongWord; AIsWrite: Boolean);
  end;

  { A word or long access at an odd address (68000 address error, vector
    3). Fc is the function code: 1/5 user/supervisor data, 2/6 program. }
  EM68kAddressError = class(Exception)
  public
    Address: LongWord;
    IsWrite: Boolean;
    Fc: Byte;
    constructor Create(AAddress: LongWord; AIsWrite: Boolean; AFc: Byte);
  end;

  { Memory and I/O seen by the CPU. Addresses are 32-bit logical; the
    68000 drives 24 address lines, so implementations mask to 24 bits.
    Sup is the S bit at the time of the access (the Lisa MMU uses it). }
  TM68kBus = class
  public
    function Read8(Addr: LongWord; Sup: Boolean): Byte; virtual; abstract;
    function Read16(Addr: LongWord; Sup: Boolean): Word; virtual; abstract;
    function Read32(Addr: LongWord; Sup: Boolean): LongWord; virtual;
    function Fetch16(Addr: LongWord; Sup: Boolean): Word; virtual;
    procedure Write8(Addr: LongWord; Value: Byte; Sup: Boolean); virtual; abstract;
    procedure Write16(Addr: LongWord; Value: Word; Sup: Boolean); virtual; abstract;
    procedure Write32(Addr: LongWord; Value: LongWord; Sup: Boolean); virtual;
    procedure ResetDevices; virtual;
  end;

  TM68000 = class;
  { Called before each instruction with the CPU about to execute at PC.
    Return True to skip normal execution (the hook changed PC itself). }
  TM68kHook = function(Cpu: TM68000): Boolean of object;

  TM68kCycleEvent = record
    StartCycle: QWord;
    Cycles: Integer;
    BusAccess: Boolean;
    Address: LongWord;
    Size: Integer;
    IsWrite, IsProgram: Boolean;
  end;

  TM68kCycleHook = procedure(Cpu: TM68000; const Event: TM68kCycleEvent) of object;

  TM68000 = class
  private
    FBus: TM68kBus;
    FOpPC: LongWord;            { address of the current instruction }
    FOp: Word;
    FPrevOpPC: LongWord;        { address of the instruction before it }
    FOpFetch: Boolean;          { fetching an opcode (for bus errors) }
    FCyc: Integer;              { clock cycles of the current step }
    FPrefetchIRQ, FPrefetchIRC: Word;
    FPrefetchAU: LongWord;
    FPrefetchValid, FNPdone, FTimingActive: Boolean;
    FTimelineCycles: QWord;
    FStepTimeline, FStepBus, FStepInternal: Integer;
    procedure AdvanceTime(Cycles: Integer; BusAccess: Boolean; Address: LongWord;
      Size: Integer; IsWrite, IsProgram: Boolean);
    procedure Idle(Cycles: Integer);
    procedure FinishIdle(Cycles: Integer);
    function BusRead8(Addr: LongWord; Sup: Boolean; IsProgram: Boolean = False): Byte;
    function BusRead16(Addr: LongWord; Sup: Boolean; IsProgram: Boolean = False): Word;
    function BusRead32(Addr: LongWord; Sup: Boolean; IsProgram: Boolean = False): LongWord;
    procedure BusWrite8(Addr: LongWord; Value: Byte; Sup: Boolean; IsProgram: Boolean = False);
    procedure BusWrite16(Addr: LongWord; Value: Word; Sup: Boolean; IsProgram: Boolean = False);
    procedure BusWrite32(Addr: LongWord; Value: LongWord; Sup: Boolean; IsProgram: Boolean = False);
    procedure BusWrite32LowFirst(Addr: LongWord; Value: LongWord; Sup: Boolean; IsProgram: Boolean = False);
    procedure LoadQueue(Address: LongWord);
    procedure LoadExceptionQueue(Address: LongWord);
    procedure EnsureQueue;
    procedure Refill;
    procedure PrefetchNext;
    procedure Jump(Address: LongWord);
    procedure ReloadQueue;
    procedure BeginStep;
    procedure EndStep;
    procedure TimedOddAccess(Addr: LongWord; IsWrite, Sup, IsProgram: Boolean);
    procedure Illegal;
    procedure Privilege;
    procedure LineA;
    procedure LineF;
  public
    D, A: array[0..7] of LongWord;   { A[7] is the active stack pointer }
    USP, SSP: LongWord;              { the inactive one is held here }
    PC: LongWord;
    { SR: T and S bits, interrupt mask; CCR flags kept separately }
    SRHigh: Word;
    FX, FN, FZ, FV, FC: Boolean;
    Stopped: Boolean;
    { Double bus fault: a bus error while stacking a bus-error frame halts
      the 68000 until reset. }
    Halted: Boolean;
    Steps: QWord;
    { 68000 clock cycles: the total, and those of the last step (its
      instruction, plus any exception or interrupt taken). Counted as
      Musashi counts them (cycles68k.inc and the data-dependent parts in
      Step). A step spent stopped counts STOP_CYCLES. }
    Cycles: QWord;
    LastCycles: Integer;
    LastTimelineCycles, LastBusCycles, LastInternalCycles, LastTimingDelta: Integer;
    CycleHook: TM68kCycleHook;
    { Set where the bus drops the write half of TAS, as on the Mega Drive. }
    TASWriteDisabled: Boolean;
    LastException: Integer;          { vector taken by the last Step, or 0 }
    { Print each exception taken (except interrupts and TRAPs) on stderr:
      step, vector, the instruction's PC, the new PC and the SR. }
    ExcLog: Boolean;
    Hook: TM68kHook;
    constructor Create(ABus: TM68kBus);
    function Sup: Boolean; inline;
    function GetSR: Word;
    procedure SetSR(V: Word);
    function GetCCR: Byte; inline;
    procedure SetCCR(V: Word); inline;
    function GetUSP: LongWord;
    function GetSSP: LongWord;
    procedure SetUSP(V: LongWord);
    procedure SetSSP(V: LongWord);
    procedure Reset;
    procedure SetPC(Address: LongWord);
    procedure Step;
    { Run up to N instructions; returns the number executed. }
    function Run(N: QWord): QWord;
    procedure Exception_(Vec: Integer; PushPC: LongWord);
    procedure BusError(Addr: LongWord; IsWrite: Boolean);
    procedure AddressError(E: EM68kAddressError);
    procedure Interrupt(Level: Integer);
    property Bus: TM68kBus read FBus;
    property OpPC: LongWord read FOpPC;
    property TimelineCycles: QWord read FTimelineCycles;
    property PrefetchIRQ: Word read FPrefetchIRQ;
    property PrefetchIRC: Word read FPrefetchIRC;
    property PrefetchAU: LongWord read FPrefetchAU;
    procedure SyncState(S: TStateIO);
  end;

const
  VEC_BUS_ERROR = 2; VEC_ADDRESS_ERROR = 3; VEC_ILLEGAL = 4; VEC_ZERO_DIVIDE = 5;
  VEC_CHK = 6; VEC_TRAPV = 7; VEC_PRIVILEGE = 8; VEC_LINE_A = 10; VEC_LINE_F = 11;
  VEC_TRAP_BASE = 32; VEC_AUTOVECTOR_BASE = 24; VEC_TRACE = 9;

implementation

{$I cycles68k.inc}

const
  STOP_CYCLES = 4;

type
  TEAClass = (ecDn, ecAn, ecInd, ecPost, ecPre, ecDisp, ecIdx, ecAbsW, ecAbsL,
              ecPCDisp, ecPCIdx, ecImm, ecBad);
  TEAClasses = set of TEAClass;
  TEAKind = (ekD, ekA, ekMem, ekImm);
  TEA = record
    Kind: TEAKind;
    Reg, Mode: Integer;
    Addr: LongWord;    { memory address, or the immediate value }
    Prog: Boolean;     { PC-relative: read from the program space }
  end;

const
  EA_ALL: TEAClasses = [ecDn..ecImm];
  EA_DATA: TEAClasses = [ecDn, ecInd..ecImm];
  EA_CONTROL: TEAClasses = [ecInd, ecDisp, ecIdx, ecAbsW, ecAbsL, ecPCDisp, ecPCIdx];
  EA_DATA_ALT: TEAClasses = [ecDn, ecInd..ecAbsL];
  EA_MEM_ALT: TEAClasses = [ecInd..ecAbsL];
  EA_CTRL_ALT: TEAClasses = [ecInd, ecDisp, ecIdx, ecAbsW, ecAbsL];

  SZMASK: array[0..2] of LongWord = ($FF, $FFFF, $FFFFFFFF);
  SZMSB: array[0..2] of LongWord = ($80, $8000, $80000000);

{ ---- bus defaults ---- }

constructor EM68kAddressError.Create(AAddress: LongWord; AIsWrite: Boolean; AFc: Byte);
begin
  inherited CreateFmt('address error at $%.6x', [AAddress and $FFFFFF]);
  Address := AAddress;
  IsWrite := AIsWrite;
  Fc := AFc;
end;

{ Raises the address error for a word or long access at an odd address. }
procedure OddAccess(Addr: LongWord; IsWrite, Sup, IsProgram: Boolean);
var fc: Byte;
begin
  if IsProgram then fc := 2 else fc := 1;
  if Sup then fc := fc or 4;
  raise EM68kAddressError.Create(Addr, IsWrite, fc);
end;

constructor EM68kBusError.Create(AAddress: LongWord; AIsWrite: Boolean);
begin
  inherited CreateFmt('bus error at $%.6x', [AAddress and $FFFFFF]);
  Address := AAddress;
  IsWrite := AIsWrite;
end;

function TM68kBus.Read32(Addr: LongWord; Sup: Boolean): LongWord;
var hi: LongWord;
begin
  hi := Read16(Addr, Sup);
  Result := (hi shl 16) or Read16(Addr + 2, Sup);
end;

function TM68kBus.Fetch16(Addr: LongWord; Sup: Boolean): Word;
begin
  Result := Read16(Addr, Sup);
end;

procedure TM68kBus.Write32(Addr: LongWord; Value: LongWord; Sup: Boolean);
begin
  Write16(Addr, Word(Value shr 16), Sup);
  Write16(Addr + 2, Word(Value), Sup);
end;

procedure TM68kBus.ResetDevices;
begin
end;

{ ---- helpers ---- }

function EAClassOf(Mode, Reg: Integer): TEAClass; inline;
begin
  case Mode of
    0: Result := ecDn;
    1: Result := ecAn;
    2: Result := ecInd;
    3: Result := ecPost;
    4: Result := ecPre;
    5: Result := ecDisp;
    6: Result := ecIdx;
  else
    case Reg of
      0: Result := ecAbsW;
      1: Result := ecAbsL;
      2: Result := ecPCDisp;
      3: Result := ecPCIdx;
      4: Result := ecImm;
    else
      Result := ecBad;
    end;
  end;
end;

function SignExt8(V: LongWord): LongWord; inline;
begin
  Result := LongWord(LongInt(ShortInt(Byte(V))));
end;

{ MULU adds 2 cycles per 1 bit of the source, MULS 2 per change between
  adjacent bits (with a 0 below bit 0), as Musashi counts them. }
function MulCycles(Src: Word; Signed: Boolean): Integer;
var f, y: Integer;
begin
  Result := 0;
  y := Src;
  f := 0;
  while y <> 0 do
  begin
    if Signed then
    begin
      if (y and 1) <> f then begin Inc(Result, 2); f := 1 - f; end;
    end
    else if (y and 1) <> 0 then Inc(Result, 2);
    y := y shr 1;
  end;
end;

function SignExt16(V: LongWord): LongWord; inline;
begin
  Result := LongWord(LongInt(SmallInt(Word(V))));
end;

function TimingMulCycles(Src: Word; Signed: Boolean): Integer;
var x: Word; n: Integer;
begin
  x := Src;
  if Signed then x := x xor Word(x shl 1);
  n := 0;
  while x <> 0 do
  begin
    Inc(n, x and 1);
    x := x shr 1;
  end;
  Result := 38 + 2 * n;
end;

function LongIdle(Mode, Reg: Integer): Integer; inline;
begin
  if (Mode >= 2) and not ((Mode = 7) and (Reg = 4)) then Result := 2
  else Result := 4;
end;

function DivUCycles(Dividend, Divisor: LongWord): Integer;
var r: LongWord; i: Integer; carry: Boolean;
begin
  if Dividend shr 16 >= Divisor then Exit(10);
  r := Dividend shr 16;
  Result := 136;
  for i := 15 downto 1 do
  begin
    carry := (r and $8000) <> 0;
    r := ((r shl 1) or ((Dividend shr i) and 1)) and $1FFFF;
    if carry then
    begin
      r := r - Divisor;
      Dec(Result, 4);
    end
    else if r >= Divisor then
    begin
      r := r - Divisor;
      Dec(Result, 2);
    end;
  end;
end;

function DivSCycles(Dividend, Divisor: LongInt): Integer;
var ad, av, q: LongWord; n: Integer;
begin
  ad := LongWord(Dividend); av := LongWord(Divisor);
  if Dividend < 0 then ad := -ad;
  if Divisor < 0 then av := -av;
  if ad shr 16 >= av then
  begin
    if Dividend < 0 then Result := 18 else Result := 16;
    Exit;
  end;
  Result := 150;
  if (Dividend < 0) and (Divisor < 0) then Inc(Result, 4)
  else if Dividend < 0 then Inc(Result, 6)
  else if Divisor < 0 then Inc(Result, 2);
  q := ad div av;
  n := 0;
  while q <> 0 do
  begin
    Inc(n, q and 1);
    q := q shr 1;
  end;
  if ((ad div av) and 1) <> 0 then Dec(n);
  Dec(Result, 2 * n);
end;

{ ---- TM68000 ---- }

constructor TM68000.Create(ABus: TM68kBus);
begin
  inherited Create;
  FBus := ABus;
  SRHigh := $2700;
  FPrefetchValid := False;
  FTimingActive := False;
  FTimelineCycles := 0;
end;

procedure TM68000.AdvanceTime(Cycles: Integer; BusAccess: Boolean; Address: LongWord;
  Size: Integer; IsWrite, IsProgram: Boolean);
var
  Event: TM68kCycleEvent;
begin
  if Cycles <= 0 then Exit;
  Event.StartCycle := FTimelineCycles;
  Event.Cycles := Cycles;
  Event.BusAccess := BusAccess;
  Event.Address := Address and $FFFFFF;
  Event.Size := Size;
  Event.IsWrite := IsWrite;
  Event.IsProgram := IsProgram;
  if Assigned(CycleHook) then CycleHook(Self, Event);
  Inc(FTimelineCycles, Cycles);
  Inc(FStepTimeline, Cycles);
  if BusAccess then Inc(FStepBus, Cycles) else Inc(FStepInternal, Cycles);
end;

procedure TM68000.Idle(Cycles: Integer);
begin
  AdvanceTime(Cycles, False, 0, 0, False, False);
end;

procedure TM68000.FinishIdle(Cycles: Integer);
begin
  if not FNPdone then PrefetchNext;
  Idle(Cycles);
end;

function TM68000.BusRead8(Addr: LongWord; Sup, IsProgram: Boolean): Byte;
begin
  AdvanceTime(4, True, Addr, 1, False, IsProgram);
  Result := FBus.Read8(Addr and $FFFFFF, Sup);
end;

function TM68000.BusRead16(Addr: LongWord; Sup, IsProgram: Boolean): Word;
begin
  AdvanceTime(4, True, Addr, 2, False, IsProgram);
  Result := FBus.Read16(Addr and $FFFFFF, Sup);
end;

function TM68000.BusRead32(Addr: LongWord; Sup, IsProgram: Boolean): LongWord;
var
  Hi: Word;
begin
  Hi := BusRead16(Addr, Sup, IsProgram);
  Result := (LongWord(Hi) shl 16) or BusRead16(Addr + 2, Sup, IsProgram);
end;

procedure TM68000.BusWrite8(Addr: LongWord; Value: Byte; Sup, IsProgram: Boolean);
begin
  AdvanceTime(4, True, Addr, 1, True, IsProgram);
  FBus.Write8(Addr and $FFFFFF, Value, Sup);
end;

procedure TM68000.BusWrite16(Addr: LongWord; Value: Word; Sup, IsProgram: Boolean);
begin
  AdvanceTime(4, True, Addr, 2, True, IsProgram);
  FBus.Write16(Addr and $FFFFFF, Value, Sup);
end;

procedure TM68000.BusWrite32(Addr: LongWord; Value: LongWord; Sup, IsProgram: Boolean);
begin
  BusWrite16(Addr, Value shr 16, Sup, IsProgram);
  BusWrite16(Addr + 2, Word(Value), Sup, IsProgram);
end;

procedure TM68000.BusWrite32LowFirst(Addr: LongWord; Value: LongWord; Sup, IsProgram: Boolean);
begin
  BusWrite16(Addr + 2, Word(Value), Sup, IsProgram);
  BusWrite16(Addr, Value shr 16, Sup, IsProgram);
end;

procedure TM68000.LoadQueue(Address: LongWord);
begin
  FPrefetchIRQ := FBus.Read16(Address and $FFFFFF, Sup);
  FPrefetchIRC := FBus.Read16((Address + 2) and $FFFFFF, Sup);
  FPrefetchAU := Address + 4;
  FPrefetchValid := True;
  FNPdone := False;
  PC := Address;
end;

procedure TM68000.LoadExceptionQueue(Address: LongWord);
begin
  AdvanceTime(4, True, Address, 2, False, True);
  FPrefetchIRC := FBus.Read16(Address and $FFFFFF, Sup);
  Idle(2);
  FPrefetchIRQ := FPrefetchIRC;
  AdvanceTime(4, True, Address + 2, 2, False, True);
  FPrefetchIRC := FBus.Read16((Address + 2) and $FFFFFF, Sup);
  FPrefetchAU := Address + 4;
  FPrefetchValid := True;
  FNPdone := True;
  PC := Address;
end;

procedure TM68000.EnsureQueue;
begin
  if not FPrefetchValid then LoadQueue(PC)
  else if PC <> FPrefetchAU - 4 then LoadQueue(PC);
end;

procedure TM68000.Refill;
begin
  FOpFetch := True;
  FPrefetchIRC := BusRead16(FPrefetchAU, Sup, True);
  FOpFetch := False;
  Inc(FPrefetchAU, 2);
  PC := FPrefetchAU - 2;
end;

procedure TM68000.PrefetchNext;
begin
  FPrefetchIRQ := FPrefetchIRC;
  Refill;
  FNPdone := True;
end;

procedure TM68000.Jump(Address: LongWord);
begin
  FPrefetchAU := Address;
  FPrefetchIRC := BusRead16(Address, Sup, True);
  Inc(FPrefetchAU, 2);
  PC := FPrefetchAU - 2;
  FNPdone := False;
end;

procedure TM68000.ReloadQueue;
begin
  Idle(4);
  Jump(PC);
end;

procedure TM68000.BeginStep;
begin
  FStepTimeline := 0;
  FStepBus := 0;
  FStepInternal := 0;
  FNPdone := False;
  FTimingActive := True;
  EnsureQueue;
end;

procedure TM68000.EndStep;
begin
  if not FTimingActive then Exit;
  LastTimelineCycles := FStepTimeline;
  LastBusCycles := FStepBus;
  LastInternalCycles := FStepInternal;
  LastTimingDelta := FStepTimeline - FCyc;
  FTimingActive := False;
end;

procedure TM68000.TimedOddAccess(Addr: LongWord; IsWrite, Sup, IsProgram: Boolean);
begin
  AdvanceTime(4, True, Addr, 2, IsWrite, IsProgram);
  OddAccess(Addr, IsWrite, Sup, IsProgram);
end;

function TM68000.Sup: Boolean;
begin
  Result := (SRHigh and $2000) <> 0;
end;

function TM68000.GetCCR: Byte;
begin
  Result := Ord(FC) or (Ord(FV) shl 1) or (Ord(FZ) shl 2) or (Ord(FN) shl 3) or
            (Ord(FX) shl 4);
end;

procedure TM68000.SetCCR(V: Word);
begin
  FC := (V and 1) <> 0;
  FV := (V and 2) <> 0;
  FZ := (V and 4) <> 0;
  FN := (V and 8) <> 0;
  FX := (V and 16) <> 0;
end;

function TM68000.GetSR: Word;
begin
  Result := (SRHigh and $A700) or GetCCR;
end;

procedure TM68000.SetSR(V: Word);
var wasSup, nowSup: Boolean;
begin
  wasSup := Sup;
  nowSup := (V and $2000) <> 0;
  if wasSup <> nowSup then
    if wasSup then
    begin
      SSP := A[7];
      A[7] := USP;
    end
    else
    begin
      USP := A[7];
      A[7] := SSP;
    end;
  SRHigh := V and $A700;
  SetCCR(V);
end;

function TM68000.GetUSP: LongWord;
begin
  if Sup then Result := USP else Result := A[7];
end;

function TM68000.GetSSP: LongWord;
begin
  if Sup then Result := A[7] else Result := SSP;
end;

procedure TM68000.SetUSP(V: LongWord);
begin
  if Sup then USP := V else A[7] := V;
end;

procedure TM68000.SetSSP(V: LongWord);
begin
  if Sup then A[7] := V else SSP := V;
end;

procedure TM68000.Reset;
begin
  SRHigh := $2700;
  FX := False; FN := False; FZ := False; FV := False; FC := False;
  Stopped := False;
  Halted := False;
  A[7] := FBus.Read32(0, True);
  PC := FBus.Read32(4, True);
  FTimelineCycles := 0;
  FStepTimeline := 0;
  FStepBus := 0;
  FStepInternal := 0;
  LastTimelineCycles := 0;
  LastBusCycles := 0;
  LastInternalCycles := 0;
  LastTimingDelta := 0;
  FTimingActive := False;
  FPrefetchValid := False;
  LoadQueue(PC);
end;

procedure TM68000.SetPC(Address: LongWord);
begin
  PC := Address;
  FPrefetchValid := False;
  FNPdone := False;
end;

procedure TM68000.Exception_(Vec: Integer; PushPC: LongWord);
var
  old: Word;
  Target: LongWord;
begin
  LastException := Vec;
  { An interrupt (or address error) adds its cycles to the step; an
    exception raised by the instruction replaces the instruction's (as
    Musashi does). }
  if ((Vec >= 24) and (Vec <= 31)) or (Vec = 3) or (Vec = VEC_TRACE) then Inc(FCyc, EXC_CYCLES[Vec])
  else FCyc := EXC_CYCLES[Vec and $FF];
  Idle(4);
  old := GetSR;
  if ExcLog and not ((Vec >= 24) and (Vec <= 47)) then
    WriteLn(StdErr, 'exception: step ', Steps, ' vector ', Vec, ' at ',
      HexStr(FOpPC and $FFFFFF, 6), ' pushed PC ', HexStr(PushPC and $FFFFFF, 6),
      ' SR ', HexStr(old, 4));
  SetSR((old or $2000) and not $8000);
  A[7] := A[7] - 4;
  if (A[7] and 1) <> 0 then TimedOddAccess(A[7], True, True, False);
  BusWrite32(A[7], PushPC, True, False);
  A[7] := A[7] - 2;
  BusWrite16(A[7], old, True, False);
  Target := BusRead32(LongWord(Vec) * 4, True, False);
  LoadExceptionQueue(Target);
  Stopped := False;
end;

procedure TM68000.BusError(Addr: LongWord; IsWrite: Boolean);
{ Group 0 frame (68000): PC, SR, instruction register, access address,
  special status word (R/W, I/N, function code). The pushed PC is an
  approximation of the 68000's (it varies with the instruction); [S].

  A fault fetching the first word at the target of a jump is the one the
  Lisa OS recovers from: that is how it loads absent code segments. Its
  handler (OS/SOURCE-EXCEPASM.TEXT, BUS_ERR) reads the instruction register,
  which still holds the jump, and backs the pushed PC up to re-run the
  jump: by 2 for RTS, JMP abs.L, JMP (An) and JSR (An), 4 for JSR d16(An)
  and 6 for JSR abs.L; for RTE it uses the access address; after RTS it
  also moves USP back by 4. So on the 68000 the jump has not pushed its
  return address and the pushed PC is these distances past the jump [C,
  from the OS handler]. Here the jump has run in full, so a JSR's push is
  undone and the PC is set to match. }
var old, ssw, fcode: Word; ret, Target: LongWord;
begin
  ret := PC;
  if FOpFetch then
  begin
    FOpFetch := False;
    ret := FOpPC + 2;                   { [S] other transfers }
    case FOp of
      $4E75, $4E73, $4EF9, $4ED0..$4ED7: ret := FPrevOpPC + 2;
      $4E90..$4E97: begin ret := FPrevOpPC + 2; A[7] := A[7] + 4; end;
      $4EA8..$4EAF: begin ret := FPrevOpPC + 4; A[7] := A[7] + 4; end;
      $4EB9: begin ret := FPrevOpPC + 6; A[7] := A[7] + 4; end;
    end;
  end
  else if (FOp shr 8) = $4A then
    { A data fault in a TST: the OS grows the stack on a fault in the
      probe TST.W d16(A7) that Lisa Pascal puts at procedure entry, and
      re-runs the probe after backing the pushed PC up by 2 (BUS_ERR in
      OS/SOURCE-EXCEPASM.TEXT). So the 68000 pushes the address of the
      word after the opcode here, whatever the addressing mode [C, from
      the OS handler]. }
    ret := FOpPC + 2;
  FCyc := EXC_CYCLES[2];
  Idle(8);
  old := GetSR;
  if ExcLog then
    WriteLn(StdErr, 'bus error: step ', Steps, ' at ', HexStr(FOpPC and $FFFFFF, 6),
      ' address ', HexStr(Addr and $FFFFFF, 6), ' write ', IsWrite, ' SR ', HexStr(old, 4));
  SetSR((old or $2000) and not $8000);
  if (old and $2000) <> 0 then fcode := 5 else fcode := 1;
  ssw := fcode;
  if not IsWrite then ssw := ssw or $10;
  A[7] := A[7] - 4;
  BusWrite32(A[7], ret, True);
  A[7] := A[7] - 2;
  BusWrite16(A[7], old, True);
  A[7] := A[7] - 2;
  BusWrite16(A[7], FOp, True);
  A[7] := A[7] - 4;
  BusWrite32(A[7], Addr, True);
  A[7] := A[7] - 2;
  BusWrite16(A[7], ssw, True);
  Target := BusRead32(VEC_BUS_ERROR * 4, True);
  LoadExceptionQueue(Target);
  Stopped := False;
end;

{ Address error (68000 PRM 6.3.9): the group 0 frame of a bus error, with
  the access address and function code of the odd access. As Musashi
  does: the PC pushed is the PC after the words fetched so far, the
  instruction's cycles are dropped for the exception's 50, and an odd
  supervisor stack while stacking the frame halts the CPU. }
procedure TM68000.AddressError(E: EM68kAddressError);
var old, ssw: Word; Target, ret: LongWord;
begin
  LastException := VEC_ADDRESS_ERROR;
  FCyc := EXC_CYCLES[VEC_ADDRESS_ERROR];
  ret := PC;
  if FNPdone then ret := FPrefetchAU - 4;
  Idle(8);
  old := GetSR;
  if ExcLog then
    WriteLn(StdErr, 'address error: step ', Steps, ' at ', HexStr(FOpPC and $FFFFFF, 6),
      ' address ', HexStr(E.Address and $FFFFFF, 6), ' write ', E.IsWrite, ' SR ', HexStr(old, 4));
  SetSR((old or $2000) and not $8000);
  ssw := E.Fc;
  if not E.IsWrite then ssw := ssw or $10;
  A[7] := A[7] - 4;
  if (A[7] and 1) <> 0 then
  begin
    PC := ret;
    raise EM68kBusError.Create(A[7], True);   { double fault }
  end;
  BusWrite32(A[7], ret, True);
  A[7] := A[7] - 2;
  BusWrite16(A[7], old, True);
  A[7] := A[7] - 2;
  BusWrite16(A[7], FOp, True);
  A[7] := A[7] - 4;
  BusWrite32(A[7], E.Address, True);
  A[7] := A[7] - 2;
  BusWrite16(A[7], ssw, True);
  Target := BusRead32(VEC_ADDRESS_ERROR * 4, True);
  LoadExceptionQueue(Target);
  Stopped := False;
end;

procedure TM68000.Interrupt(Level: Integer);
var mask: Integer;
begin
  mask := (SRHigh shr 8) and 7;
  if (Level < 7) and (Level <= mask) then Exit;
  Idle(6);
  AdvanceTime(4, True, Level, 0, False, False);
  Exception_(VEC_AUTOVECTOR_BASE + Level, PC);
  SRHigh := (SRHigh and not $0700) or Word(Level shl 8);
end;

procedure TM68000.Illegal;
begin
  Exception_(VEC_ILLEGAL, FOpPC);
end;

procedure TM68000.Privilege;
begin
  Exception_(VEC_PRIVILEGE, FOpPC);
end;

procedure TM68000.LineA;
begin
  Exception_(VEC_LINE_A, FOpPC);
end;

procedure TM68000.LineF;
begin
  Exception_(VEC_LINE_F, FOpPC);
end;

function TM68000.Run(N: QWord): QWord;
var done: QWord;
begin
  done := 0;
  while done < N do
  begin
    try
      while done < N do
      begin
        Step;
        Inc(done);
        Inc(Cycles, FCyc);
        LastCycles := FCyc;
      end;
    except
      on E: EM68kAddressError do
      begin
        Inc(done);
        try
          AddressError(E);
          Inc(Cycles, FCyc);
          LastCycles := FCyc;
        except
          on EM68kBusError do begin Halted := True; Stopped := True; end;
          on EM68kAddressError do begin Halted := True; Stopped := True; end;
        end;
        EndStep;
        if Halted then Break;
      end;
      on E: EM68kBusError do
      begin
        Inc(done);
        try
          BusError(E.Address, E.IsWrite);
          Inc(Cycles, FCyc);
          LastCycles := FCyc;
        except
          on EM68kBusError do
          begin
            Halted := True;
            Stopped := True;
          end;
        end;
        EndStep;
        if Halted then Break;
      end;
    end;
  end;
  Result := done;
end;

procedure TM68000.Step;
var
  op: Word;
  tracing: Boolean;

  function Fetch16: Word; inline;
  begin
    if (PC and 1) <> 0 then TimedOddAccess(PC, False, Sup, True);
    Result := FPrefetchIRC;
    Refill;
  end;

  function Fetch32: LongWord; inline;
  var hi: LongWord;
  begin
    hi := Fetch16;
    Result := (hi shl 16) or Fetch16;
  end;

  function ReadMem(Addr: LongWord; Size: Integer; IsProgram: Boolean = False): LongWord; inline;
  begin
    if (Size <> 0) and ((Addr and 1) <> 0) then TimedOddAccess(Addr, False, Sup, IsProgram);
    case Size of
      0: Result := BusRead8(Addr, Sup, IsProgram);
      1: Result := BusRead16(Addr, Sup, IsProgram);
    else
      Result := BusRead32(Addr, Sup, IsProgram);
    end;
  end;

  procedure WriteMem(Addr: LongWord; Size: Integer; V: LongWord); inline;
  begin
    if (Size <> 0) and ((Addr and 1) <> 0) then TimedOddAccess(Addr, True, Sup, False);
    case Size of
      0: BusWrite8(Addr, Byte(V), Sup);
      1: BusWrite16(Addr, Word(V), Sup);
    else
      BusWrite32(Addr, V, Sup);
    end;
  end;

  procedure WriteMemLowFirst(Addr: LongWord; Size: Integer; V: LongWord); inline;
  begin
    if (Size <> 0) and ((Addr and 1) <> 0) then
      if Size = 2 then TimedOddAccess(Addr + 2, True, Sup, False)
      else TimedOddAccess(Addr, True, Sup, False);
    case Size of
      0: BusWrite8(Addr, Byte(V), Sup);
      1: BusWrite16(Addr, Word(V), Sup);
    else
      BusWrite32LowFirst(Addr, V, Sup);
    end;
  end;

  procedure Push32(V: LongWord);
  begin
    A[7] := A[7] - 4;
    if (A[7] and 1) <> 0 then TimedOddAccess(A[7], True, Sup, False);
    BusWrite32(A[7], V, Sup);
  end;

  function Pop16: Word;
  begin
    if (A[7] and 1) <> 0 then
    begin                                    { as Musashi: A7 moves first }
      A[7] := A[7] + 2;
      TimedOddAccess(A[7] - 2, False, Sup, False);
    end;
    Result := BusRead16(A[7], Sup);
    A[7] := A[7] + 2;
  end;

  function Pop32: LongWord;
  begin
    if (A[7] and 1) <> 0 then
    begin                                    { as Musashi: A7 moves first }
      A[7] := A[7] + 4;
      TimedOddAccess(A[7] - 4, False, Sup, False);
    end;
    Result := BusRead32(A[7], Sup);
    A[7] := A[7] + 4;
  end;

  function ReadPredec(Reg, Size: Integer): LongWord;
  var addr, lo: LongWord; step: LongWord;
  begin
    if Size <> 2 then
    begin
      if Size = 0 then begin if Reg = 7 then step := 2 else step := 1; end
      else step := 2;
      A[Reg] := A[Reg] - step;
      Result := ReadMem(A[Reg], Size);
    end
    else
    begin
      addr := A[Reg];
      A[Reg] := addr - 4;
      if (A[Reg] and 1) <> 0 then TimedOddAccess(A[Reg], False, Sup, False);
      lo := ReadMem(addr - 2, 1);
      Result := (ReadMem(addr - 4, 1) shl 16) or lo;
    end;
  end;

  procedure WriteXResult(Reg, Size: Integer; V: LongWord);
  begin
    if Size <> 2 then
    begin
      if not FNPdone then PrefetchNext;
      WriteMem(A[Reg], Size, V);
    end
    else
    begin
      WriteMem(A[Reg] + 2, 1, V);
      if not FNPdone then PrefetchNext;
      WriteMem(A[Reg], 1, V shr 16);
    end;
  end;

  { brief extension word index: base + d8 + Xn }
  function IndexValue(Base: LongWord; Ext: Word): LongWord;
  var idx: LongWord; r: Integer;
  begin
    r := (Ext shr 12) and 7;
    if (Ext and $8000) <> 0 then idx := A[r] else idx := D[r];
    if (Ext and $0800) = 0 then idx := SignExt16(idx);
    Result := Base + SignExt8(Ext) + idx;
  end;

  function IndexAddr(Base: LongWord): LongWord;
  begin
    Result := IndexValue(Base, Fetch16);
  end;

  function CtrlTarget(Mode, Reg: Integer): LongWord;
  var hi: LongWord;
  begin
    case Mode of
      2: Result := A[Reg];
      5:
        begin
          Idle(2);
          Result := A[Reg] + SignExt16(FPrefetchIRC);
        end;
      6:
        begin
          Idle(6);
          Result := IndexValue(A[Reg], FPrefetchIRC);
        end;
    else
      case Reg of
        0:
          begin
            Idle(2);
            Result := SignExt16(FPrefetchIRC);
          end;
        1:
          begin
            hi := Fetch16;
            Result := (hi shl 16) or FPrefetchIRC;
          end;
        2:
          begin
            Idle(2);
            Result := PC + SignExt16(FPrefetchIRC);
          end;
      else
        Idle(6);
        Result := IndexValue(PC, FPrefetchIRC);
      end;
    end;
  end;

  { Resolve an effective address. Size 0/1/2 (byte/word/long) sets the
    increment for (An)+/-(An) and the immediate width. }
  function ResolveEAEx(Mode, Reg, Size: Integer; Timed: Boolean): TEA;
  var step: LongWord; base: LongWord;
  begin
    Result.Reg := Reg;
    Result.Mode := Mode;
    Result.Prog := False;
    if Timed and ((Mode = 4) or (Mode = 6) or ((Mode = 7) and (Reg = 3))) then Idle(2);
    case Mode of
      0: Result.Kind := ekD;
      1: Result.Kind := ekA;
      2: begin Result.Kind := ekMem; Result.Addr := A[Reg]; end;
      3: begin
           Result.Kind := ekMem;
           if Size = 0 then begin if Reg = 7 then step := 2 else step := 1; end
           else if Size = 1 then step := 2 else step := 4;
           Result.Addr := A[Reg];
           A[Reg] := A[Reg] + step;
         end;
      4: begin
           Result.Kind := ekMem;
           if Size = 0 then begin if Reg = 7 then step := 2 else step := 1; end
           else if Size = 1 then step := 2 else step := 4;
           A[Reg] := A[Reg] - step;
           Result.Addr := A[Reg];
         end;
      5: begin Result.Kind := ekMem; Result.Addr := A[Reg] + SignExt16(Fetch16); end;
      6: begin Result.Kind := ekMem; Result.Addr := IndexAddr(A[Reg]); end;
    else
      Result.Kind := ekMem;
      case Reg of
        0: Result.Addr := SignExt16(Fetch16);
        1: Result.Addr := Fetch32;
        2: begin base := PC; Result.Addr := base + SignExt16(Fetch16); Result.Prog := True; end;
        3: begin base := PC; Result.Addr := IndexAddr(base); Result.Prog := True; end;
        4: begin
             Result.Kind := ekImm;
             if Size = 2 then Result.Addr := Fetch32
             else if Size = 1 then Result.Addr := Fetch16
             else Result.Addr := Fetch16 and $FF;
           end;
      end;
    end;
  end;

  function ResolveEA(Mode, Reg, Size: Integer): TEA; inline;
  begin
    Result := ResolveEAEx(Mode, Reg, Size, True);
  end;

  function GetEA(const E: TEA; Size: Integer): LongWord;
  begin
    case E.Kind of
      ekD: Result := D[E.Reg] and SZMASK[Size];
      ekA: Result := A[E.Reg] and SZMASK[Size];
      ekImm: Result := E.Addr and SZMASK[Size];
    else
      if E.Prog and (Size <> 0) and ((E.Addr and 1) <> 0) then TimedOddAccess(E.Addr, False, Sup, True);
      Result := ReadMem(E.Addr, Size, E.Prog);
    end;
  end;

  procedure SetEA(const E: TEA; Size: Integer; V: LongWord);
  begin
    case E.Kind of
      ekD: D[E.Reg] := (D[E.Reg] and not SZMASK[Size]) or (V and SZMASK[Size]);
      ekA: A[E.Reg] := V;
      ekMem: WriteMem(E.Addr, Size, V);
    end;
  end;

  procedure WriteBackEA(const E: TEA; Size: Integer; V: LongWord);
  begin
    if (E.Kind = ekMem) and (Size <> 0) and ((E.Addr and 1) <> 0) then
    begin
      SetEA(E, Size, V);
      Exit;
    end;
    if not FNPdone then PrefetchNext;
    if E.Kind = ekMem then WriteMemLowFirst(E.Addr, Size, V)
    else SetEA(E, Size, V);
  end;

  procedure SetNZ(V: LongWord; Size: Integer); inline;
  begin
    V := V and SZMASK[Size];
    FN := (V and SZMSB[Size]) <> 0;
    FZ := V = 0;
  end;

  procedure LogicFlags(V: LongWord; Size: Integer); inline;
  begin
    SetNZ(V, Size);
    FV := False;
    FC := False;
  end;

  function DoAdd(Dst, Src: LongWord; Size: Integer; WithX: Boolean): LongWord;
  var r, m: LongWord;
  begin
    m := SZMSB[Size];
    Dst := Dst and SZMASK[Size];
    Src := Src and SZMASK[Size];
    r := Dst + Src;
    if WithX and FX then r := r + 1;
    r := r and SZMASK[Size];
    FC := (((Src and Dst) or (not r and (Src or Dst))) and m) <> 0;
    FV := (((Src xor r) and (Dst xor r)) and m) <> 0;
    FX := FC;
    FN := (r and m) <> 0;
    if WithX then begin if r <> 0 then FZ := False; end
    else FZ := r = 0;
    Result := r;
  end;

  { Dst - Src; SetX false for CMP }
  function DoSub(Dst, Src: LongWord; Size: Integer; WithX, SetX: Boolean): LongWord;
  var r, m: LongWord;
  begin
    m := SZMSB[Size];
    Dst := Dst and SZMASK[Size];
    Src := Src and SZMASK[Size];
    r := Dst - Src;
    if WithX and FX then r := r - 1;
    r := r and SZMASK[Size];
    FC := (((Src and not Dst) or (r and not Dst) or (Src and r)) and m) <> 0;
    FV := (((Src xor Dst) and (r xor Dst)) and m) <> 0;
    if SetX then FX := FC;
    FN := (r and m) <> 0;
    if WithX then begin if r <> 0 then FZ := False; end
    else FZ := r = 0;
    Result := r;
  end;

  function Cond(CC: Integer): Boolean;
  begin
    case CC of
      0: Result := True;
      1: Result := False;
      2: Result := not FC and not FZ;
      3: Result := FC or FZ;
      4: Result := not FC;
      5: Result := FC;
      6: Result := not FZ;
      7: Result := FZ;
      8: Result := not FV;
      9: Result := FV;
      10: Result := not FN;
      11: Result := FN;
      12: Result := FN = FV;
      13: Result := FN <> FV;
      14: Result := (FN = FV) and not FZ;
    else
      Result := FZ or (FN <> FV);
    end;
  end;

  function ModeOK(Mode, Reg: Integer; const Allowed: TEAClasses): Boolean; inline;
  begin
    Result := EAClassOf(Mode, Reg) in Allowed;
  end;

  { ---------------- line 0 ---------------- }
  procedure Line0;
  var mode, reg, size, bitn, dn, opm: Integer;
      e: TEA; imm, v, r, addr: LongWord; sz: Integer; w: Word;
  begin
    mode := (op shr 3) and 7;
    reg := op and 7;
    if (op and $0100) <> 0 then
    begin
      dn := (op shr 9) and 7;
      if mode = 1 then
      begin                                  { MOVEP }
        opm := (op shr 6) and 7;
        addr := A[reg] + SignExt16(Fetch16);
        case opm of
          4: begin
               w := (BusRead8(addr, Sup) shl 8) or BusRead8(addr + 2, Sup);
               D[dn] := (D[dn] and $FFFF0000) or w;
             end;
          5: D[dn] := (LongWord(BusRead8(addr, Sup)) shl 24) or
                      (LongWord(BusRead8(addr + 2, Sup)) shl 16) or
                      (LongWord(BusRead8(addr + 4, Sup)) shl 8) or
                      BusRead8(addr + 6, Sup);
          6: begin
               BusWrite8(addr, Byte(D[dn] shr 8), Sup);
               BusWrite8(addr + 2, Byte(D[dn]), Sup);
             end;
          7: begin
               BusWrite8(addr, Byte(D[dn] shr 24), Sup);
               BusWrite8(addr + 2, Byte(D[dn] shr 16), Sup);
               BusWrite8(addr + 4, Byte(D[dn] shr 8), Sup);
               BusWrite8(addr + 6, Byte(D[dn]), Sup);
             end;
        end;
        Exit;
      end;
      { dynamic bit operations }
      opm := (op shr 6) and 3;
      if opm = 0 then
      begin
        if not ModeOK(mode, reg, EA_DATA) then begin Illegal; Exit; end;
      end
      else if not ModeOK(mode, reg, EA_DATA_ALT) then begin Illegal; Exit; end;
      bitn := D[dn];
      if mode = 0 then begin sz := 2; bitn := bitn and 31; end
      else begin sz := 0; bitn := bitn and 7; end;
      e := ResolveEA(mode, reg, sz);
      v := GetEA(e, sz);
      FZ := (v and (LongWord(1) shl bitn)) = 0;
      case opm of
        1: r := v xor (LongWord(1) shl bitn);
        2: r := v and not (LongWord(1) shl bitn);
        3: r := v or (LongWord(1) shl bitn);
      else
        r := v;
      end;
      if opm = 0 then
      begin
        if (e.Kind = ekD) or (e.Kind = ekImm) then FinishIdle(2);
      end
      else if e.Kind = ekD then
      begin
        addr := bitn;
        SetEA(e, sz, r);
        if opm = 2 then bitn := 4 else bitn := 2;
        if addr >= 16 then Inc(bitn, 2);
        FinishIdle(bitn);
      end
      else WriteBackEA(e, sz, r);
      Exit;
    end;

    case (op shr 9) and 7 of
      4: begin                               { static bit operations }
           opm := (op shr 6) and 3;
           if opm = 0 then
           begin
             if not ModeOK(mode, reg, EA_DATA - [ecImm]) then begin Illegal; Exit; end;
           end
           else if not ModeOK(mode, reg, EA_DATA_ALT) then begin Illegal; Exit; end;
           bitn := Fetch16 and $FF;
           if mode = 0 then begin sz := 2; bitn := bitn and 31; end
           else begin sz := 0; bitn := bitn and 7; end;
           e := ResolveEA(mode, reg, sz);
           v := GetEA(e, sz);
           FZ := (v and (LongWord(1) shl bitn)) = 0;
           case opm of
             1: r := v xor (LongWord(1) shl bitn);
             2: r := v and not (LongWord(1) shl bitn);
             3: r := v or (LongWord(1) shl bitn);
           else
             r := v;
           end;
           if opm = 0 then
           begin
             if e.Kind = ekD then FinishIdle(2);
           end
           else if e.Kind = ekD then
           begin
             SetEA(e, sz, r);
             if opm = 2 then sz := 4 else sz := 2;
             if bitn >= 16 then Inc(sz, 2);
             FinishIdle(sz);
           end
           else WriteBackEA(e, sz, r);
           Exit;
         end;
      7: begin Illegal; Exit; end;
    end;

    size := (op shr 6) and 3;
    { to CCR / SR }
    if (mode = 7) and (reg = 4) then
    begin
      case op of
        $003C, $023C, $0A3C:
          begin
            w := Fetch16 and $1F;
            case op of
              $003C: SetCCR(GetCCR or w);
              $023C: SetCCR(GetCCR and w);
            else
              SetCCR(GetCCR xor w);
            end;
          end;
        $007C, $027C, $0A7C:
          begin
            if not Sup then begin Privilege; Exit; end;
            w := Fetch16;
            case op of
              $007C: SetSR(GetSR or w);
              $027C: SetSR(GetSR and w);
            else
              SetSR(GetSR xor w);
            end;
          end;
      else
        begin Illegal; Exit; end;
      end;
      Idle(4);
      ReloadQueue;
      Exit;
    end;
    if (size = 3) or not ModeOK(mode, reg, EA_DATA_ALT) then begin Illegal; Exit; end;
    if size = 2 then imm := Fetch32
    else if size = 1 then imm := Fetch16
    else imm := Fetch16 and $FF;
    e := ResolveEA(mode, reg, size);
    v := GetEA(e, size);
    case (op shr 9) and 7 of
      0: begin r := v or imm; LogicFlags(r, size); end;
      1: begin r := v and imm; LogicFlags(r, size); end;
      2: r := DoSub(v, imm, size, False, True);
      3: r := DoAdd(v, imm, size, False);
      5: begin r := v xor imm; LogicFlags(r, size); end;
      6:
        begin
          DoSub(v, imm, size, False, False);
          if (e.Kind = ekD) and (size = 2) then FinishIdle(2);
          Exit;
        end;
    else
      Illegal;
      Exit;
    end;
    if e.Kind = ekD then
    begin
      SetEA(e, size, r);
      if size = 2 then FinishIdle(4);
    end
    else WriteBackEA(e, size, r);
  end;

  { ---------------- MOVE ---------------- }
  procedure LineMove;
  var size, smode, sreg, dmode, dreg: Integer; es, ed: TEA; v, next: LongWord;
  begin
    case op shr 12 of
      1: size := 0;
      3: size := 1;
    else
      size := 2;
    end;
    smode := (op shr 3) and 7; sreg := op and 7;
    dmode := (op shr 6) and 7; dreg := (op shr 9) and 7;
    if not ModeOK(smode, sreg, EA_ALL) or ((size = 0) and (smode = 1)) then
    begin Illegal; Exit; end;
    if dmode = 1 then
    begin                                    { MOVEA }
      if size = 0 then begin Illegal; Exit; end;
      es := ResolveEA(smode, sreg, size);
      v := GetEA(es, size);
      if size = 1 then v := SignExt16(v);
      A[dreg] := v;
      Exit;
    end;
    if not ModeOK(dmode, dreg, EA_DATA_ALT) then begin Illegal; Exit; end;
    es := ResolveEA(smode, sreg, size);
    v := GetEA(es, size);
    if (dmode = 7) and (dreg = 1) and (smode >= 2) and
      not ((smode = 7) and (sreg = 4)) then
    begin
      next := Fetch16;
      ed.Kind := ekMem;
      ed.Addr := (next shl 16) or FPrefetchIRC;
      if (size <> 0) and ((ed.Addr and 1) <> 0) then
      begin
        Refill;
        SetEA(ed, size, v);
      end
      else
      begin
        SetEA(ed, size, v);
        Refill;
      end;
    end
    else
    begin
      ed := ResolveEAEx(dmode, dreg, size, dmode <> 4);
      if dmode = 4 then
      begin
        if size = 2 then
        begin
          next := BusRead16(FPrefetchAU, Sup, True);
          WriteMemLowFirst(ed.Addr, size, v);
          FPrefetchIRQ := FPrefetchIRC;
          FPrefetchIRC := Word(next);
          Inc(FPrefetchAU, 2);
          FNPdone := True;
        end
        else
        begin
          PrefetchNext;
          WriteMemLowFirst(ed.Addr, size, v);
        end;
      end
      else SetEA(ed, size, v);
    end;
    LogicFlags(v, size);
  end;

  { ---------------- MOVEM ---------------- }
  procedure Movem;
  var mode, reg, sz, i, n: Integer; mask: Word; e: TEA; addr, inc, v: LongWord;
  begin
    mode := (op shr 3) and 7; reg := op and 7;
    if (op and $40) <> 0 then begin sz := 2; inc := 4; end else begin sz := 1; inc := 2; end;
    if (op and $0400) = 0 then
    begin                                    { registers to memory }
      if not (ModeOK(mode, reg, EA_CTRL_ALT) or (mode = 4)) then begin Illegal; Exit; end;
      mask := Fetch16;
      if mode = 4 then
      begin
        addr := A[reg];
        for i := 0 to 15 do
          if (mask and (1 shl i)) <> 0 then
          begin
            n := 15 - i;                       { bit 0 = A7 ... bit 15 = D0 }
            addr := addr - inc;
            if n >= 8 then v := A[n - 8] else v := D[n];
            WriteMemLowFirst(addr, sz, v);
          end;
        A[reg] := addr;
      end
      else
      begin
        e := ResolveEA(mode, reg, sz);
        addr := e.Addr;
        for i := 0 to 15 do
          if (mask and (1 shl i)) <> 0 then
          begin
            if i >= 8 then v := A[i - 8] else v := D[i];
            WriteMem(addr, sz, v);
            addr := addr + inc;
          end;
      end;
    end
    else
    begin                                    { memory to registers }
      if not (ModeOK(mode, reg, EA_CONTROL) or (mode = 3)) then begin Illegal; Exit; end;
      mask := Fetch16;
      if mode = 3 then addr := A[reg]
      else begin e := ResolveEA(mode, reg, sz); addr := e.Addr; end;
      for i := 0 to 15 do
        if (mask and (1 shl i)) <> 0 then
        begin
          if (mode = 7) and (reg >= 2) and ((addr and 1) <> 0) then
            TimedOddAccess(addr, False, Sup, True);   { PC-relative: program space }
          v := ReadMem(addr, sz);
          if sz = 1 then v := SignExt16(v);
          if i >= 8 then A[i - 8] := v else D[i] := v;
          addr := addr + inc;
        end;
      ReadMem(addr, 1, (mode = 7) and (reg >= 2));
      if mode = 3 then A[reg] := addr;
    end;
  end;

  { ---------------- line 4 ---------------- }
  procedure Line4;
  var mode, reg, size: Integer; e: TEA; v, res, addr: LongWord; w: Word;
      src, bound: LongInt;
  begin
    mode := (op shr 3) and 7; reg := op and 7;
    if (op and $0100) <> 0 then
    begin
      if (op and $01C0) = $01C0 then
      begin                                  { LEA }
        if not ModeOK(mode, reg, EA_CONTROL) then begin Illegal; Exit; end;
        e := ResolveEA(mode, reg, 2);
        if (mode = 6) or ((mode = 7) and (reg = 3)) then Idle(2);
        A[(op shr 9) and 7] := e.Addr;
      end
      else if (op and $01C0) = $0180 then
      begin                                  { CHK.W }
        if not ModeOK(mode, reg, EA_DATA) then begin Illegal; Exit; end;
        e := ResolveEA(mode, reg, 1);
        bound := SmallInt(Word(GetEA(e, 1)));
        src := SmallInt(Word(D[(op shr 9) and 7]));
        FZ := src = 0; FV := False; FC := False;
        if (src >= 0) and (src <= bound) then
        begin
          Idle(6);
          Exit;
        end;
        FN := src < 0;
        if (src < 0) and (src <= bound) and (Int64(bound) - Int64(src) <= 32767) then Idle(6)
        else Idle(4);
        Exception_(VEC_CHK, PC);
      end
      else
        Illegal;
      Exit;
    end;

    case (op shr 8) and $F of
      $0, $2, $4, $6:
        begin
          size := (op shr 6) and 3;
          if size = 3 then
          begin
            case (op shr 8) and $F of
              $0: begin                      { MOVE from SR }
                    if not ModeOK(mode, reg, EA_DATA_ALT) then begin Illegal; Exit; end;
                    e := ResolveEA(mode, reg, 1);
                    if (e.Kind = ekMem) and ((e.Addr and 1) = 0) then v := GetEA(e, 1);
                    if e.Kind = ekD then
                    begin
                      SetEA(e, 1, GetSR);
                      FinishIdle(2);
                    end
                    else WriteBackEA(e, 1, GetSR);
                  end;
              $4: begin                      { MOVE to CCR }
                    if not ModeOK(mode, reg, EA_DATA) then begin Illegal; Exit; end;
                    e := ResolveEA(mode, reg, 1);
                    SetCCR(GetEA(e, 1));
                    ReloadQueue;
                  end;
              $6: begin                      { MOVE to SR }
                    if not ModeOK(mode, reg, EA_DATA) then begin Illegal; Exit; end;
                    if not Sup then begin Privilege; Exit; end;
                    e := ResolveEA(mode, reg, 1);
                    SetSR(GetEA(e, 1));
                    ReloadQueue;
                  end;
            else
              Illegal;                       { MOVE from CCR is 68010+ }
            end;
            Exit;
          end;
          if not ModeOK(mode, reg, EA_DATA_ALT) then begin Illegal; Exit; end;
          e := ResolveEA(mode, reg, size);
          case (op shr 8) and $F of
            $0: begin                        { NEGX }
                  v := GetEA(e, size);
                  res := DoSub(0, v, size, True, True);
                  if e.Kind = ekD then
                  begin
                    SetEA(e, size, res);
                    if size = 2 then FinishIdle(2);
                  end
                  else WriteBackEA(e, size, res);
                end;
            $2: begin                        { CLR }
                  if e.Kind = ekMem then
                  begin                      { 68000 reads first; an odd address faults as the write }
                    if (size <> 0) and ((e.Addr and 1) <> 0) then TimedOddAccess(e.Addr, True, Sup, False);
                    ReadMem(e.Addr, size);
                  end;
                  if e.Kind = ekD then
                  begin
                    SetEA(e, size, 0);
                    if size = 2 then FinishIdle(2);
                  end
                  else WriteBackEA(e, size, 0);
                  FN := False; FZ := True; FV := False; FC := False;
                end;
            $4: begin                        { NEG }
                  v := GetEA(e, size);
                  res := DoSub(0, v, size, False, True);
                  if e.Kind = ekD then
                  begin
                    SetEA(e, size, res);
                    if size = 2 then FinishIdle(2);
                  end
                  else WriteBackEA(e, size, res);
                end;
            $6: begin                        { NOT }
                  v := GetEA(e, size);
                  res := not v;
                  LogicFlags(res, size);
                  if e.Kind = ekD then
                  begin
                    SetEA(e, size, res);
                    if size = 2 then FinishIdle(2);
                  end
                  else WriteBackEA(e, size, res);
                end;
          end;
        end;
      $8:
        case (op shr 6) and 3 of
          0: begin                           { NBCD }
               if not ModeOK(mode, reg, EA_DATA_ALT) then begin Illegal; Exit; end;
               e := ResolveEA(mode, reg, 0);
               v := GetEA(e, 0);
               res := ($9A - v - Ord(FX)) and $FF;
               if res <> $9A then
               begin
                 FV := (not res and $80) <> 0;
                 if (res and $0F) = $0A then res := ((res and $F0) + $10) and $FF;
                 FV := FV and ((res and $80) <> 0);
                 if e.Kind = ekD then
                 begin
                   SetEA(e, 0, res);
                   FinishIdle(2);
                 end
                 else WriteBackEA(e, 0, res);
                 if res <> 0 then FZ := False;
                 FC := True; FX := True;
               end
               else
               begin
                 FV := False; FC := False; FX := False;
                 if e.Kind = ekD then FinishIdle(2)
                 else WriteBackEA(e, 0, 0);
               end;
               FN := (res and $80) <> 0;
             end;
          1: if mode = 0 then
             begin                           { SWAP }
               v := D[reg];
               D[reg] := (v shl 16) or (v shr 16);
               LogicFlags(D[reg], 2);
             end
             else
             begin                           { PEA }
               if not ModeOK(mode, reg, EA_CONTROL) then begin Illegal; Exit; end;
               e := ResolveEA(mode, reg, 2);
               if (mode = 6) or ((mode = 7) and (reg = 3)) then Idle(2);
               if not ((mode = 7) and (reg < 2)) then PrefetchNext;
               Push32(e.Addr);
             end;
          2, 3:
             if mode = 0 then
             begin                           { EXT }
               if (op and $40) = 0 then
               begin
                 w := Word(SignExt8(D[reg]));
                 D[reg] := (D[reg] and $FFFF0000) or w;
                 LogicFlags(w, 1);
               end
               else
               begin
                 D[reg] := SignExt16(D[reg]);
                 LogicFlags(D[reg], 2);
               end;
             end
             else
               Movem;
        end;
      $A:
        begin
          size := (op shr 6) and 3;
          if size = 3 then
          begin
            if op = $4AFC then begin Illegal; Exit; end;
            if not ModeOK(mode, reg, EA_DATA_ALT) then begin Illegal; Exit; end;
            e := ResolveEA(mode, reg, 0);     { TAS }
            v := GetEA(e, 0);
            LogicFlags(v, 0);
            if e.Kind = ekMem then Idle(2);
            if (e.Kind = ekMem) and TASWriteDisabled then Idle(4)
            else SetEA(e, 0, v or $80);
            Exit;
          end;
          if not ModeOK(mode, reg, EA_DATA_ALT) then begin Illegal; Exit; end;
          e := ResolveEA(mode, reg, size);    { TST }
          LogicFlags(GetEA(e, size), size);
        end;
      $C:
        if (op and $80) <> 0 then Movem else Illegal;
      $E:
        case (op shr 6) and 3 of
          1:
            case (op shr 3) and 7 of
              0, 1: Exception_(VEC_TRAP_BASE + (op and $F), PC);
              2: begin                       { LINK }
                   if reg = 7 then
                   begin                     { pushes the decremented A7 }
                     A[7] := A[7] - 4;
                     if (A[7] and 1) <> 0 then TimedOddAccess(A[7], True, Sup, False);
                     BusWrite32(A[7], A[7], Sup);
                   end
                   else
                     Push32(A[reg]);
                   A[reg] := A[7];
                   A[7] := A[7] + SignExt16(Fetch16);
                 end;
              3: begin                       { UNLK }
                   addr := A[reg];
                   if (addr and 1) <> 0 then
                   begin                     { as Musashi: A7 moves first, but
                                               UNLK A7 reads before it moves, so
                                               a fault leaves A7 as it was }
                     if reg <> 7 then A[7] := addr + 4;
                     TimedOddAccess(addr, False, Sup, False);
                   end;
                   v := BusRead32(addr, Sup);
                   A[7] := addr + 4;
                   A[reg] := v;
                 end;
              4: if not Sup then Privilege else USP := A[reg];
              5: if not Sup then Privilege else A[reg] := USP;
              6:
                case reg of
                  0: if not Sup then Privilege
                     else
                     begin
                       FBus.ResetDevices;
                       Idle(128);
                     end;
                  1: ;                       { NOP }
                  2: if not Sup then Privilege
                     else
                     begin
                       w := FPrefetchIRC;
                       SetSR(w);
                       Idle(4);
                       Stopped := True;
                       FNPdone := True;
                       PC := FPrefetchAU;
                     end;
                  3: if not Sup then Privilege
                     else
                     begin                   { RTE }
                       w := Pop16;
                       v := Pop32;
                       SetSR(w);
                       Jump(v);
                     end;
                  5: Jump(Pop32);            { RTS }
                  6: if FV then Exception_(VEC_TRAPV, PC);
                  7: begin                   { RTR }
                       w := Pop16;
                       SetCCR(w);
                       Jump(Pop32);
                     end;
                else
                  Illegal;                   { RTD (4) is 68010+ }
                end;
            else
              Illegal;                       { MOVEC is 68010+ }
            end;
          2: begin                           { JSR }
               if not ModeOK(mode, reg, EA_CONTROL) then begin Illegal; Exit; end;
               addr := CtrlTarget(mode, reg);
               v := PC;
               if mode <> 2 then v := v + 2;
               if ((A[7] - 4) and 1) <> 0 then
               begin
                 PC := v;
                 Push32(v);
               end
               else
               begin
                 Jump(addr);
                 Push32(v);
               end;
             end;
          3: begin                           { JMP }
               if not ModeOK(mode, reg, EA_CONTROL) then begin Illegal; Exit; end;
               Jump(CtrlTarget(mode, reg));
             end;
        else
          Illegal;
        end;
    else
      Illegal;
    end;
  end;

  { ---------------- line 5 ---------------- }
  procedure Line5;
  var mode, reg, size, cc: Integer; e: TEA; v, q: LongWord; w: Word; base: LongWord;
  begin
    mode := (op shr 3) and 7; reg := op and 7;
    size := (op shr 6) and 3;
    if size = 3 then
    begin
      cc := (op shr 8) and $F;
      if mode = 1 then
      begin                                  { DBcc }
        base := PC;
        w := FPrefetchIRC;
        if Cond(cc) then
        begin
          Idle(4);
          Refill;
        end
        else
        begin
          Idle(2);
          v := (D[reg] - 1) and $FFFF;
          D[reg] := (D[reg] and $FFFF0000) or v;
          if v <> $FFFF then Jump(base + SignExt16(w))
          else
          begin
            q := base + SignExt16(w);
            if (q and 1) = 0 then ReadMem(q, 1, True) else Idle(4);
            Refill;
          end;
        end;
        Exit;
      end;
      if not ModeOK(mode, reg, EA_DATA_ALT) then begin Illegal; Exit; end;
      e := ResolveEA(mode, reg, 0);          { Scc }
      if e.Kind = ekMem then v := GetEA(e, 0);
      if Cond(cc) then
      begin
        if e.Kind = ekD then FinishIdle(2);
        WriteBackEA(e, 0, $FF);
      end
      else
        WriteBackEA(e, 0, 0);
      Exit;
    end;
    q := (op shr 9) and 7;
    if q = 0 then q := 8;
    if mode = 1 then
    begin                                    { ADDQ/SUBQ to An: long, no flags }
      if size = 0 then begin Illegal; Exit; end;
      if (op and $0100) = 0 then A[reg] := A[reg] + q else A[reg] := A[reg] - q;
      FinishIdle(4);
      Exit;
    end;
    if not ModeOK(mode, reg, EA_DATA_ALT) then begin Illegal; Exit; end;
    e := ResolveEA(mode, reg, size);
    v := GetEA(e, size);
    if (op and $0100) = 0 then v := DoAdd(v, q, size, False)
    else v := DoSub(v, q, size, False, True);
    if e.Kind = ekD then
    begin
      SetEA(e, size, v);
      if size = 2 then FinishIdle(4);
    end
    else WriteBackEA(e, size, v);
  end;

  { ---------------- line 6 ---------------- }
  procedure Line6;
  var cc: Integer; base, disp: LongWord; wordDisp: Boolean;
  begin
    cc := (op shr 8) and $F;
    base := PC;
    disp := op and $FF;
    wordDisp := disp = 0;
    if wordDisp then disp := SignExt16(FPrefetchIRC) else disp := SignExt8(disp);
    if cc = 1 then
    begin                                    { BSR }
      Idle(2);
      if wordDisp then Push32(base + 2) else Push32(base);
      Jump(base + disp);
    end
    else if Cond(cc) then
    begin
      Idle(2);
      Jump(base + disp);
    end
    else
    begin
      Idle(4);
      if wordDisp then Refill;
    end;
  end;

  { ---------------- lines 8 / C (OR, AND, MUL, DIV, ABCD, SBCD, EXG) ---------------- }
  function Bcd(Dst, Src: LongWord; IsAdd: Boolean): LongWord;
  var res: LongWord; vtmp: LongWord;
  begin
    if IsPackedBcd(Dst) and IsPackedBcd(Src) then
    begin
      res := PacifistBcd(Dst, Src, IsAdd, FX, FC, FV);
      FX := FC;
      FN := (res and $80) <> 0;
      if res <> 0 then FZ := False;
      Exit(res);
    end;
    if IsAdd then
    begin
      res := (Src and $0F) + (Dst and $0F) + Ord(FX);
      vtmp := not res;
      if res > 9 then res := res + 6;
      res := res + (Src and $F0) + (Dst and $F0);
      FC := res > $99;
      if FC then res := res - $A0;
    end
    else
    begin
      res := (Dst and $0F) - (Src and $0F) - Ord(FX);
      vtmp := not res;
      if res > 9 then res := res - 6;
      res := res + (Dst and $F0) - (Src and $F0);
      FC := res > $99;
      if FC then res := res + $A0;
    end;
    FX := FC;
    res := res and $FF;
    FV := ((vtmp and res) and $80) <> 0;
    FN := (res and $80) <> 0;
    if res <> 0 then FZ := False;
    Result := res;
  end;

  procedure LineLogicMulDiv(IsAnd: Boolean);
  var mode, reg, dn, opm, size: Integer; e: TEA; v, r, q, rm: LongWord;
      dividend, sq, sr2: Int64; sdiv: LongInt; prod: Int64;
  begin
    mode := (op shr 3) and 7; reg := op and 7;
    dn := (op shr 9) and 7;
    opm := (op shr 6) and 7;
    case opm of
      3, 7:
        begin
          if not ModeOK(mode, reg, EA_DATA) then begin Illegal; Exit; end;
          e := ResolveEA(mode, reg, 1);
          v := GetEA(e, 1);
          if IsAnd then
          begin
            Inc(FCyc, MulCycles(Word(v), opm = 7));
            if opm = 3 then r := (D[dn] and $FFFF) * v
            else
            begin
              prod := Int64(SmallInt(Word(D[dn]))) * Int64(SmallInt(Word(v)));
              r := LongWord(prod);
            end;
            D[dn] := r;
            LogicFlags(r, 2);
            FinishIdle(TimingMulCycles(Word(v), opm = 7) - 4);
          end
          else if opm = 3 then
          begin                              { DIVU }
            if v = 0 then
            begin
              FC := False;
              Idle(4);
              Exception_(VEC_ZERO_DIVIDE, PC);
              Exit;
            end;
            dividend := D[dn];
            q := dividend div v;
            rm := dividend mod v;
            if q > $FFFF then begin FV := True; FC := False; end
            else
            begin
              D[dn] := (rm shl 16) or q;
              SetNZ(q, 1); FV := False; FC := False;
            end;
            Idle(DivUCycles(LongWord(dividend), v) - 4);
          end
          else
          begin                              { DIVS }
            sdiv := SmallInt(Word(v));
            if sdiv = 0 then
            begin
              FC := False;
              Idle(4);
              Exception_(VEC_ZERO_DIVIDE, PC);
              Exit;
            end;
            dividend := LongInt(D[dn]);
            sq := dividend div sdiv;         { truncates toward zero }
            sr2 := dividend - sq * sdiv;
            if (sq < -32768) or (sq > 32767) then begin FV := True; FC := False; end
            else
            begin
              D[dn] := ((LongWord(sr2) and $FFFF) shl 16) or (LongWord(sq) and $FFFF);
              SetNZ(LongWord(sq), 1); FV := False; FC := False;
            end;
            Idle(DivSCycles(LongInt(dividend), sdiv) - 4);
          end;
        end;
      0, 1, 2:
        begin
          size := opm;
          if not ModeOK(mode, reg, EA_DATA) then begin Illegal; Exit; end;
          e := ResolveEA(mode, reg, size);
          v := GetEA(e, size);
          if IsAnd then r := D[dn] and v else r := D[dn] or v;
          r := r and SZMASK[size];
          D[dn] := (D[dn] and not SZMASK[size]) or r;
          LogicFlags(r, size);
          if size = 2 then FinishIdle(LongIdle(mode, reg));
        end;
      4, 5, 6:
        begin
          if mode <= 1 then
          begin
            if opm = 4 then
            begin                            { ABCD / SBCD }
              if mode = 0 then
              begin
                r := Bcd(D[dn] and $FF, D[reg] and $FF, IsAnd);
                D[dn] := (D[dn] and $FFFFFF00) or r;
                FinishIdle(2);
              end
              else
              begin
                Idle(2);
                v := ReadPredec(reg, 0);
                r := ReadPredec(dn, 0);
                r := Bcd(r, v, IsAnd);
                WriteXResult(dn, 0, r);
              end;
            end
            else if IsAnd and (opm = 5) and (mode = 0) then
            begin                            { EXG Dx,Dy }
              v := D[dn]; D[dn] := D[reg]; D[reg] := v;
            end
            else if IsAnd and (opm = 5) and (mode = 1) then
            begin                            { EXG Ax,Ay }
              v := A[dn]; A[dn] := A[reg]; A[reg] := v;
            end
            else if IsAnd and (opm = 6) and (mode = 1) then
            begin                            { EXG Dx,Ay }
              v := D[dn]; D[dn] := A[reg]; A[reg] := v;
            end
            else
            begin
              Illegal;
              Exit;
            end;
            if IsAnd and (opm >= 5) then FinishIdle(2);
            Exit;
          end;
          size := opm - 4;
          if not ModeOK(mode, reg, EA_MEM_ALT) then begin Illegal; Exit; end;
          e := ResolveEA(mode, reg, size);
          v := GetEA(e, size);
          if IsAnd then r := D[dn] and v else r := D[dn] or v;
          LogicFlags(r, size);
          WriteBackEA(e, size, r);
        end;
    end;
  end;

  { ---------------- lines 9 / D (SUB, ADD and friends) ---------------- }
  procedure LineAddSub(IsAdd: Boolean);
  var mode, reg, dn, opm, size: Integer; e: TEA; v, r: LongWord;
  begin
    mode := (op shr 3) and 7; reg := op and 7;
    dn := (op shr 9) and 7;
    opm := (op shr 6) and 7;
    case opm of
      3, 7:
        begin                                { ADDA / SUBA }
          if opm = 3 then size := 1 else size := 2;
          if not ModeOK(mode, reg, EA_ALL) then begin Illegal; Exit; end;
          e := ResolveEA(mode, reg, size);
          v := GetEA(e, size);
          if size = 1 then v := SignExt16(v);
          if IsAdd then A[dn] := A[dn] + v else A[dn] := A[dn] - v;
          if size = 1 then FinishIdle(4) else FinishIdle(LongIdle(mode, reg));
        end;
      0, 1, 2:
        begin
          size := opm;
          if not ModeOK(mode, reg, EA_ALL) or ((size = 0) and (mode = 1)) then
          begin Illegal; Exit; end;
          e := ResolveEA(mode, reg, size);
          v := GetEA(e, size);
          if IsAdd then r := DoAdd(D[dn], v, size, False)
          else r := DoSub(D[dn], v, size, False, True);
          D[dn] := (D[dn] and not SZMASK[size]) or r;
          if size = 2 then FinishIdle(LongIdle(mode, reg));
        end;
    else
      begin
        size := opm - 4;
        if mode <= 1 then
        begin                                { ADDX / SUBX }
          if mode = 0 then
          begin
            if IsAdd then r := DoAdd(D[dn], D[reg], size, True)
            else r := DoSub(D[dn], D[reg], size, True, True);
            D[dn] := (D[dn] and not SZMASK[size]) or r;
            if size = 2 then FinishIdle(4);
          end
          else
          begin
            Idle(2);
            v := ReadPredec(reg, size);
            r := ReadPredec(dn, size);
            if IsAdd then r := DoAdd(r, v, size, True)
            else r := DoSub(r, v, size, True, True);
            WriteXResult(dn, size, r);
          end;
          Exit;
        end;
        if not ModeOK(mode, reg, EA_MEM_ALT) then begin Illegal; Exit; end;
        e := ResolveEA(mode, reg, size);
        v := GetEA(e, size);
        if IsAdd then r := DoAdd(v, D[dn], size, False)
        else r := DoSub(v, D[dn], size, False, True);
        WriteBackEA(e, size, r);
      end;
    end;
  end;

  { ---------------- line B (CMP, CMPA, CMPM, EOR) ---------------- }
  procedure LineB;
  var mode, reg, dn, opm, size: Integer; e, e2: TEA; v, r: LongWord;
  begin
    mode := (op shr 3) and 7; reg := op and 7;
    dn := (op shr 9) and 7;
    opm := (op shr 6) and 7;
    case opm of
      0, 1, 2:
        begin                                { CMP }
          size := opm;
          if not ModeOK(mode, reg, EA_ALL) or ((size = 0) and (mode = 1)) then
          begin Illegal; Exit; end;
          e := ResolveEA(mode, reg, size);
          DoSub(D[dn], GetEA(e, size), size, False, False);
          if size = 2 then FinishIdle(2);
        end;
      3, 7:
        begin                                { CMPA }
          if opm = 3 then size := 1 else size := 2;
          if not ModeOK(mode, reg, EA_ALL) then begin Illegal; Exit; end;
          e := ResolveEA(mode, reg, size);
          v := GetEA(e, size);
          if size = 1 then v := SignExt16(v);
          DoSub(A[dn], v, 2, False, False);
          FinishIdle(2);
        end;
    else
      begin
        size := opm - 4;
        if mode = 1 then
        begin                                { CMPM }
          e := ResolveEA(3, reg, size);
          v := GetEA(e, size);
          e2 := ResolveEA(3, dn, size);
          DoSub(GetEA(e2, size), v, size, False, False);
          Exit;
        end;
        if not ModeOK(mode, reg, EA_DATA_ALT) then begin Illegal; Exit; end;
        e := ResolveEA(mode, reg, size);     { EOR }
        r := GetEA(e, size) xor D[dn];
        LogicFlags(r, size);
        if e.Kind = ekD then
        begin
          SetEA(e, size, r);
          if size = 2 then FinishIdle(4);
        end
        else WriteBackEA(e, size, r);
      end;
    end;
  end;

  { ---------------- line E (shifts and rotates) ---------------- }
  procedure LineE;
  var mode, reg, size, typ, cnt, i: Integer; left: Boolean; e: TEA;
      v, msb, mask, oldmsb: LongWord; c, x, ov: Boolean;
  begin
    mode := (op shr 3) and 7; reg := op and 7;
    size := (op shr 6) and 3;
    left := (op and $0100) <> 0;
    if size = 3 then
    begin                                    { memory shift, word, count 1 }
      if (op and $0800) <> 0 then begin Illegal; Exit; end;
      if not ModeOK(mode, reg, EA_MEM_ALT) then begin Illegal; Exit; end;
      typ := (op shr 9) and 3;
      size := 1;
      cnt := 1;
      e := ResolveEA(mode, reg, 1);
      v := GetEA(e, 1);
    end
    else
    begin
      typ := (op shr 3) and 3;
      cnt := (op shr 9) and 7;
      if (op and $20) <> 0 then cnt := D[cnt] and 63
      else if cnt = 0 then cnt := 8;
      v := D[reg] and SZMASK[size];
    end;
    mask := SZMASK[size];
    msb := SZMSB[size];
    c := False; x := FX; ov := False;
    for i := 1 to cnt do
    begin
      case typ of
        0: if left then
           begin                             { ASL }
             oldmsb := v and msb;
             c := oldmsb <> 0;
             v := (v shl 1) and mask;
             if (v and msb) <> oldmsb then ov := True;
             x := c;
           end
           else
           begin                             { ASR }
             c := (v and 1) <> 0;
             v := (v shr 1) or (v and msb);
             x := c;
           end;
        1: if left then
           begin c := (v and msb) <> 0; v := (v shl 1) and mask; x := c; end
           else
           begin c := (v and 1) <> 0; v := v shr 1; x := c; end;
        2: if left then
           begin                             { ROXL }
             c := (v and msb) <> 0;
             v := ((v shl 1) and mask) or Ord(x);
             x := c;
           end
           else
           begin                             { ROXR }
             c := (v and 1) <> 0;
             v := v shr 1;
             if x then v := v or msb;
             x := c;
           end;
        3: if left then
           begin
             c := (v and msb) <> 0;
             v := ((v shl 1) and mask) or Ord(c);
           end
           else
           begin
             c := (v and 1) <> 0;
             v := v shr 1;
             if c then v := v or msb;
           end;
      end;
    end;
    if (typ = 2) and (cnt = 0) then c := FX;
    if typ <> 3 then FX := x;
    FC := c;
    FV := ov;
    SetNZ(v, size);
    if (op shr 6) and 3 = 3 then WriteBackEA(e, 1, v)
    else
    begin
      D[reg] := (D[reg] and not mask) or v;
      cnt := 2 + 2 * cnt;
      if size = 2 then Inc(cnt, 2);
      FinishIdle(cnt);
    end;
  end;

  { The data-dependent cycles Musashi adds to its table, for the 68000,
    worked out before the instruction runs (MULU/MULS add theirs). }
  function ExtraCycles: Integer;
  var n, m: Integer; w: Word;
  begin
    Result := 0;
    case op shr 12 of
      $4:
        if op = $4E70 then
        begin
          if Sup then Result := 132                { RESET }
        end
        else if ((op and $FB80) = $4880) and ((op and $38) >= $10) then  { MOVEM }
        begin
          w := FPrefetchIRC;
          m := 0;
          for n := 0 to 15 do if ((w shr n) and 1) <> 0 then Inc(m);
          if (op and $40) <> 0 then Result := 8 * m else Result := 4 * m;
        end;
      $5:
        if (op and $C0) = $C0 then
        begin
          if (op and $38) = $08 then               { DBcc }
          begin
            if not Cond((op shr 8) and $F) then
              if (D[op and 7] and $FFFF) = 0 then Result := 2 else Result := -2;
          end
          else if ((op and $38) = 0) and (((op shr 8) and $F) >= 2) and
            Cond((op shr 8) and $F) then Result := 2;   { Scc Dn, true }
        end;
      $6:
        if (((op shr 8) and $F) >= 2) and not Cond((op shr 8) and $F) then
          if (op and $FF) = 0 then Result := 2 else Result := -2;  { Bcc not taken }
      $E:
        if (op and $C0) <> $C0 then                { shift/rotate register }
        begin
          if (op and $20) <> 0 then n := D[(op shr 9) and 7] and 63
          else n := (((op shr 9) - 1) and 7) + 1;
          Result := 2 * n;
        end;
    end;
  end;

begin
  FCyc := 0;
  BeginStep;
  if Halted then
  begin
    EndStep;
    Exit;
  end;
  { The hook runs even after STOP, so the machine can deliver an interrupt. }
  if Assigned(Hook) then
    if Hook(Self) then
    begin
      Inc(Steps);
      Inc(FCyc, STOP_CYCLES);
      Idle(STOP_CYCLES);
      EndStep;
      Exit;
    end;
  if Stopped then
  begin
    Inc(FCyc, STOP_CYCLES);
    Idle(STOP_CYCLES);
    EndStep;
    Exit;
  end;
  LastException := 0;
  { Trace (68000 PRM 6.3.8): with T set when an instruction starts, a trace
    exception (vector 9) follows it, pushing the next PC. As in Musashi,
    an instruction that takes another exception is not traced. }
  tracing := (SRHigh and $8000) <> 0;
  FPrevOpPC := FOpPC;
  FOpPC := FPrefetchAU - 4;
  if (FOpPC and 1) <> 0 then TimedOddAccess(FOpPC, False, Sup, True);
  PC := FPrefetchAU - 2;
  op := FPrefetchIRQ;
  FOpFetch := False;
  FOp := op;
  FNPdone := False;
  Inc(Steps);
  Inc(FCyc, OP_CYCLES[op] + ExtraCycles);
  case op shr 12 of
    $0: Line0;
    $1, $2, $3: LineMove;
    $4: Line4;
    $5: Line5;
    $6: Line6;
    $7: if (op and $0100) <> 0 then Illegal
        else
        begin
          D[(op shr 9) and 7] := SignExt8(op);
          LogicFlags(D[(op shr 9) and 7], 2);
        end;
    $8: LineLogicMulDiv(False);
    $9: LineAddSub(False);
    $A: LineA;
    $B: LineB;
    $C: LineLogicMulDiv(True);
    $D: LineAddSub(True);
    $E: LineE;
    $F: LineF;
  end;
  if tracing and (LastException = 0) then
  begin
    if Stopped then PC := FPrefetchAU
    else if FNPdone then PC := FPrefetchAU - 4
    else PC := FPrefetchAU - 2;
    Exception_(VEC_TRACE, PC);
  end;
  if not FNPdone then PrefetchNext;
  if Stopped then PC := FPrefetchAU else PC := FPrefetchAU - 4;
  EndStep;
end;

procedure TM68000.SyncState(S: TStateIO);
var k: Integer;
begin
  S.Section('cpu68000');
  for k := 0 to 7 do begin S.L(D[k]); S.L(A[k]); end;
  S.L(USP); S.L(SSP); S.L(PC); S.W(SRHigh);
  S.Bool(FX); S.Bool(FN); S.Bool(FZ); S.Bool(FV); S.Bool(FC);
  S.Bool(Stopped); S.Bool(Halted);
  S.Q(Steps); S.Q(Cycles); S.I(LastCycles); S.I(LastException);
  S.L(FOpPC); S.W(FOp); S.L(FPrevOpPC); S.Bool(FOpFetch); S.I(FCyc);
  S.W(FPrefetchIRQ); S.W(FPrefetchIRC); S.L(FPrefetchAU);
  S.Bool(FPrefetchValid); S.Bool(FNPdone);
  S.Q(FTimelineCycles);
  S.I(FStepTimeline); S.I(FStepBus); S.I(FStepInternal);
  S.I(LastTimelineCycles); S.I(LastBusCycles); S.I(LastInternalCycles);
  S.I(LastTimingDelta);
  if not S.Saving then FTimingActive := False;
end;

end.
