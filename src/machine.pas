{ Mega Drive machine and shared-bus scheduler. Hardware mapping follows RetroMul's
  MIT-licensed MD.Console model; see NOTICE and third_party/licenses. }
unit machine;

{$mode objfpc}{$H+}{$Q-}{$R-}

interface

uses
  Classes, SysUtils, Math, m68k, cartridge, mapper, vdp, audio, input, MD.Z80,
  savestate;

type
  TMegadriveMachine = class(TM68kBus)
  private
    FCartridge: TMDCartridge;
    FMapper: TMDMapper;
    FCPU: TM68000;
    FZ80: TZ80State;
    FZ80Callbacks: TZ80ReadAndWriteCallbacks;
    FVDP: TMegadriveVDP;
    FAudio: TMegadriveAudio;
    FInput: TMDInput;
    FRAM: array[0..65535] of Byte;
    FZRAM: array[0..8191] of Byte;
    FMasterClock, FLines: Integer;
    FZ80Time, FFrameTarget, FCPUBaseTime: Int64;
    FBusRequested, FZReset: Boolean;
    FZBank: Cardinal;
    FFrameNumber: QWord;
    FLastVDPLine: Integer;
    function CPUHook(Cpu: TM68000): Boolean;
    procedure CPUCycle(Cpu: TM68000; const Event: TM68kCycleEvent);
    procedure AdvanceMachine(Target: Int64);
    function VDPRead(Address: Cardinal): Word;
    function ReadZ80(Address: Word): Byte;
    procedure WriteZ80(Address: Word; Value: Byte);
    function ReadBusWord(Address: Cardinal): Word;
    function ReadBusByte(Address: Cardinal): Byte;
    procedure WriteBusWord(Address: Cardinal; Value: Word; HighByte, LowByte: Boolean);
    procedure WriteBusByte(Address: Cardinal; Value: Byte);
    procedure SyncZ80(Target: Int64);
    procedure UpdateIRQ;
    procedure CheckZ80Interrupt;
    procedure SyncMachine(S: TStateIO);
    procedure SyncStream(Stream: TStream; Saving: Boolean);
  public
    constructor Create(ROM: TMDCartridge);
    destructor Destroy; override;
    procedure Reset;
    procedure ResetMainCPU;
    procedure RunInstruction;
    procedure RunInstructions(Count: QWord);
    procedure RunFrame;
    procedure RunMasterCycles(Cycles: Int64);
    procedure PulseLevel7;
    procedure SetInput(Port: Integer; Buttons: TMDButtons);
    procedure LoadBattery(const FileName: string);
    procedure SaveBattery(const FileName: string);
    procedure SavePPM(const FileName: string);
    procedure SaveState(const FileName: string);
    procedure LoadState(const FileName: string);
    function Read8(Addr: LongWord; Sup: Boolean): Byte; override;
    function Read16(Addr: LongWord; Sup: Boolean): Word; override;
    procedure Write8(Addr: LongWord; Value: Byte; Sup: Boolean); override;
    procedure Write16(Addr: LongWord; Value: Word; Sup: Boolean); override;
    function FramesPerSecond: Double;
    property CPU: TM68000 read FCPU;
    property Z80: TZ80State read FZ80;
    property VDP: TMegadriveVDP read FVDP;
    property Audio: TMegadriveAudio read FAudio;
    property Input: TMDInput read FInput;
    property Cartridge: TMDCartridge read FCartridge;
    property Mapper: TMDMapper read FMapper;
    property MasterClock: Integer read FMasterClock;
    property FrameNumber: QWord read FFrameNumber;
    property BusRequested: Boolean read FBusRequested;
    property Z80InReset: Boolean read FZReset;
  end;

implementation

function Z80ReadCallback(UserData: Pointer; Address: Cardinal): Cardinal;
begin
  Result := TMegadriveMachine(UserData).ReadZ80(Address and $FFFF);
end;

procedure Z80WriteCallback(UserData: Pointer; Address, Value: Cardinal);
begin
  TMegadriveMachine(UserData).WriteZ80(Address and $FFFF, Value and $FF);
end;

function ROMFingerprint(ROM: TMDCartridge; out ROMSize: QWord): QWord;
var
  I: Integer;
begin
  Result := 14695981039346656037;
  ROMSize := Length(ROM.Data);
  for I := 0 to Length(ROM.Data) - 1 do
  begin
    Result := Result xor ROM.Data[I];
    Result := Result * 1099511628211;
  end;
end;

constructor TMegadriveMachine.Create(ROM: TMDCartridge);
begin
  inherited Create;
  FCartridge := ROM;
  FMapper := TMDMapper.Create(FCartridge);
  FVDP := TMegadriveVDP.Create;
  FAudio := TMegadriveAudio.Create;
  FInput := TMDInput.Create;
  FCPU := TM68000.Create(Self);
  FMasterClock := 53693175;
  FLines := 262;
  if FCartridge.Region = Europe then
  begin
    FMasterClock := 53203424;
    FLines := 313;
  end;
  FillChar(FZ80Callbacks, SizeOf(FZ80Callbacks), 0);
  FZ80Callbacks.UserData := Self;
  FZ80Callbacks.ReadCallback := @Z80ReadCallback;
  FZ80Callbacks.WriteCallback := @Z80WriteCallback;
  FZ80Callbacks.PortReadCallback := @Z80ReadCallback;
  FZ80Callbacks.PortWriteCallback := @Z80WriteCallback;
  FCPU.Hook := @CPUHook;
  FCPU.CycleHook := @CPUCycle;
  FCPU.TASWriteDisabled := True;
  Reset;
end;

destructor TMegadriveMachine.Destroy;
begin
  FCPU.Free;
  FInput.Free;
  FAudio.Free;
  FVDP.Free;
  FMapper.Free;
  FCartridge.Free;
  inherited Destroy;
end;

procedure TMegadriveMachine.Reset;
begin
  FMapper.Reset;
  FCartridge.ResetSRAMControl;
  FillChar(FRAM, SizeOf(FRAM), 0);
  FillChar(FZRAM, SizeOf(FZRAM), 0);
  FVDP.Reset(FLines = 313);
  FVDP.OnReadWord := @VDPRead;
  FAudio.Reset(FMasterClock);
  FInput.Reset;
  FInput.Advance(0, FMasterClock);
  Z80StateInitialise(FZ80);
  Z80Reset(FZ80);
  FZ80Time := 0;
  FFrameTarget := Int64(FLines) * VDP_LINE_CYCLES;
  FBusRequested := False;
  FZReset := True;
  FZBank := 0;
  FFrameNumber := 0;
  FLastVDPLine := 0;
  FCPUBaseTime := 0;
  FCPU.Reset;
end;

procedure TMegadriveMachine.ResetMainCPU;
begin
  FCPUBaseTime := FVDP.MasterTime;
  FCPU.Reset;
end;

function TMegadriveMachine.VDPRead(Address: Cardinal): Word;
begin
  Result := ReadBusWord(Address);
end;

function TMegadriveMachine.ReadZ80(Address: Word): Byte;
var
  BankAddress: Cardinal;
  V: Word;
begin
  case Address of
    $0000..$3FFF: Result := FZRAM[Address and $1FFF];
    $4000..$5FFF: Result := FAudio.YMStatus;
    $7F00..$7F1F:
      begin
        case Address and $1E of
          0, 2: V := FVDP.ReadData;
          4, 6: V := FVDP.ReadControl;
          8, 10, 12, 14: V := FVDP.ReadHV;
        else
          V := $FFFF;
        end;
        if (Address and 1) = 0 then Result := V shr 8
        else Result := V and $FF;
      end;
    $8000..$FFFF:
      begin
        BankAddress := FZBank or (Address and $7FFF);
        Result := ReadBusByte(BankAddress);
      end;
  else
    Result := $FF;
  end;
end;

procedure TMegadriveMachine.WriteZ80(Address: Word; Value: Byte);
var
  BankAddress: Cardinal;
begin
  case Address of
    $0000..$3FFF: FZRAM[Address and $1FFF] := Value;
    $4000..$5FFF: FAudio.WriteYM(Address, Value);
    $6000..$60FF:
      FZBank := ((FZBank shr 1) or (Cardinal(Value and 1) shl 23)) and $FF8000;
    $7F00..$7F1F:
      begin
        { Same decoding as the 68000 side, including the PSG at $7F11. }
        WriteBusByte($C00000 or (Address and $1F), Value);
      end;
    $8000..$FFFF:
      begin
        BankAddress := FZBank or (Address and $7FFF);
        WriteBusByte(BankAddress, Value);
      end;
  end;
end;

function TMegadriveMachine.ReadBusWord(Address: Cardinal): Word;
var
  Index: Cardinal;
  V: Byte;
begin
  Address := Address and $FFFFFE;
  if FMapper.Read(Address, Result) then
  begin
    if Address < $400000 then
    begin
      if FCartridge.SRAMIndex(Address, Index) then
        Result := (Result and $00FF) or (Word(FCartridge.ReadSRAM(Address)) shl 8);
      if FCartridge.SRAMIndex(Address + 1, Index) then
        Result := (Result and $FF00) or FCartridge.ReadSRAM(Address + 1);
    end;
    Exit;
  end;
  if Address >= $E00000 then
  begin
    Result := (Word(FRAM[Address and $FFFF]) shl 8) or FRAM[(Address + 1) and $FFFF];
    Exit;
  end;
  if (Address >= $A00000) and (Address <= $A0FFFF) then
  begin
    if (Address >= $A04000) and (Address <= $A04003) then
    begin
      Result := Word(FAudio.YMStatus) * $101;
      Exit;
    end;
    Result := $FFFF;
    if FBusRequested and not FZReset then
      Result := (Word(ReadZ80(Address and $7FFF)) shl 8) or
        ReadZ80((Address + 1) and $7FFF);
    Exit;
  end;
  if (Address >= $A10000) and (Address <= $A1001E) then
  begin
    Index := (Address and $1F) shr 1;
    if Index = 0 then
    begin
      case FCartridge.Region of
        Japan: V := $20;
        Europe: V := $E0;
      else
        V := $A0;
      end;
    end
    else
      V := FInput.ReadIO(Index);
    Result := Word(V) * $101;
    Exit;
  end;
  if Address = $A11100 then
  begin
    Result := Word(Ord(not FBusRequested or FZReset)) shl 8;
    Exit;
  end;
  if Address = $A11200 then
  begin
    Result := Word(Ord(not FZReset)) shl 8;
    Exit;
  end;
  if (Address and $E700E0) = $C00000 then
  begin
    case Address and $1E of
      0, 2: Result := FVDP.ReadData;
      4, 6: Result := FVDP.ReadControl;
      8, 10, 12, 14: Result := FVDP.ReadHV;
    else
      Result := $FFFF;
    end;
    Exit;
  end;
  Result := $FFFF;
end;

function TMegadriveMachine.ReadBusByte(Address: Cardinal): Byte;
var
  V: Word;
begin
  V := ReadBusWord(Address);
  if (Address and 1) = 0 then Result := V shr 8
  else Result := V and $FF;
end;

procedure TMegadriveMachine.WriteBusWord(Address: Cardinal; Value: Word;
  HighByte, LowByte: Boolean);
var
  V: Byte;
begin
  Address := Address and $FFFFFE;
  if FMapper.Write(Address, Value, HighByte, LowByte) then Exit;
  if Address < $400000 then
  begin
    if HighByte then FCartridge.WriteSRAM(Address, Value shr 8);
    if LowByte then FCartridge.WriteSRAM(Address + 1, Value and $FF);
    Exit;
  end;
  if Address >= $E00000 then
  begin
    if HighByte then FRAM[Address and $FFFF] := Value shr 8;
    if LowByte then FRAM[(Address + 1) and $FFFF] := Value and $FF;
    Exit;
  end;
  if (Address >= $A00000) and (Address <= $A0FFFF) then
  begin
    if (Address >= $A04000) and (Address <= $A04003) then
    begin
      if HighByte then FAudio.WriteYM(Address, Value shr 8);
      if LowByte then FAudio.WriteYM(Address + 1, Value and $FF);
      Exit;
    end;
    if (Address >= $A06000) and (Address <= $A060FF) then
    begin
      if LowByte then V := Value and $FF else V := Value shr 8;
      FZBank := ((FZBank shr 1) or (Cardinal(V and 1) shl 23)) and $FF8000;
      Exit;
    end;
    if FBusRequested and not FZReset then
    begin
      if HighByte then WriteZ80(Address and $7FFF, Value shr 8);
      if LowByte then WriteZ80((Address + 1) and $7FFF, Value and $FF);
    end;
    Exit;
  end;
  if (Address >= $A10000) and (Address <= $A1001E) then
  begin
    if LowByte then V := Value and $FF else V := Value shr 8;
    FInput.WriteIO((Address and $1F) shr 1, V);
    Exit;
  end;
  if Address = $A11100 then
  begin
    { Bit 8 of the word, so bit 0 of the even byte: 1 requests the Z80 bus. }
    if HighByte then FBusRequested := (Value and $0100) <> 0;
    Exit;
  end;
  if Address = $A11200 then
  begin
    { 0 asserts reset, which also resets the YM2612; $0100 releases it. }
    if HighByte then
    begin
      FZReset := (Value and $0100) = 0;
      if FZReset then
      begin
        Z80Reset(FZ80);
        FAudio.ResetFM;
      end;
    end;
    Exit;
  end;
  if (Address = $A130F0) and LowByte then
  begin
    FCartridge.WriteSRAMControl(Value and $FF);
    Exit;
  end;
  if (Address and $E700E0) = $C00000 then
  begin
    if (Address and $18) = $10 then
    begin
      if LowByte then FAudio.WritePSG(Value and $FF);
      Exit;
    end;
    { The VDP sees a byte write on both halves of its bus. }
    if not LowByte then Value := (Value and $FF00) or (Value shr 8)
    else if not HighByte then Value := (Value and $FF) * $101;
    case Address and $1E of
      0, 2: FVDP.WriteData(Value);
      4, 6:
        begin
          FVDP.WriteControl(Value);
          { Memory DMA holds the 68000 off the bus. }
          Inc(FCPUBaseTime, FVDP.TakeStall);
        end;
    end;
  end;
end;

procedure TMegadriveMachine.WriteBusByte(Address: Cardinal; Value: Byte);
begin
  if (Address and 1) = 0 then
    WriteBusWord(Address, Word(Value) shl 8, True, False)
  else
    WriteBusWord(Address - 1, Value, False, True);
end;

function TMegadriveMachine.Read8(Addr: LongWord; Sup: Boolean): Byte;
begin
  Result := ReadBusByte(Addr and $FFFFFF);
end;

function TMegadriveMachine.Read16(Addr: LongWord; Sup: Boolean): Word;
begin
  Result := ReadBusWord(Addr and $FFFFFF);
end;

procedure TMegadriveMachine.Write8(Addr: LongWord; Value: Byte; Sup: Boolean);
begin
  WriteBusByte(Addr and $FFFFFF, Value);
end;

procedure TMegadriveMachine.Write16(Addr: LongWord; Value: Word; Sup: Boolean);
begin
  WriteBusWord(Addr and $FFFFFF, Value, True, True);
end;

procedure TMegadriveMachine.SyncZ80(Target: Int64);
var
  Cycles: Cardinal;
begin
  while FZ80Time < Target do
  begin
    if FBusRequested or FZReset then
    begin
      FZ80Time := Target;
      Break;
    end;
    FZ80.Cycles := 0;
    Cycles := Z80DoInstruction(FZ80, FZ80Callbacks);
    if Cycles = 0 then Cycles := 1;
    Inc(FZ80Time, Int64(Cycles) * 15);
  end;
end;

procedure TMegadriveMachine.UpdateIRQ;
var
  Level, Mask: Integer;
begin
  Level := FVDP.InterruptLevel;
  if Level = 0 then Exit;
  Mask := (FCPU.GetSR shr 8) and 7;
  if (Level = 7) or (Level > Mask) then
  begin
    FCPU.Interrupt(Level);
    FVDP.Acknowledge(Level);
  end;
end;

function TMegadriveMachine.CPUHook(Cpu: TM68000): Boolean;
begin
  UpdateIRQ;
  Result := False;
end;

procedure TMegadriveMachine.AdvanceMachine(Target: Int64);
const
  { Short enough that a long DMA stall cannot step over a line. }
  MaxStep = 1000;
begin
  while FVDP.MasterTime < Target do
  begin
    FVDP.Advance(Min(Target - FVDP.MasterTime, MaxStep));
    SyncZ80(FVDP.MasterTime);
    FAudio.Advance(FVDP.MasterTime);
    FInput.Advance(FVDP.MasterTime, FMasterClock);
    CheckZ80Interrupt;
  end;
end;

procedure TMegadriveMachine.CPUCycle(Cpu: TM68000; const Event: TM68kCycleEvent);
begin
  AdvanceMachine(FCPUBaseTime + Int64(Event.StartCycle) * 7);
end;

procedure TMegadriveMachine.CheckZ80Interrupt;
begin
  if (FVDP.Line = FVDP.ActiveLines) and (FLastVDPLine <> FVDP.ActiveLines) then
    Z80Interrupt(FZ80, 1);
  if ((FVDP.Line = FVDP.ActiveLines + 1) or (FVDP.Line = 0)) and
    (FLastVDPLine <> FVDP.Line) then
    Z80Interrupt(FZ80, 0);
  FLastVDPLine := FVDP.Line;
end;

procedure TMegadriveMachine.RunInstruction;
begin
  FCPU.Run(1);
  if FCPU.Halted then AdvanceMachine(FVDP.MasterTime + 28)
  else AdvanceMachine(FCPUBaseTime + Int64(FCPU.TimelineCycles) * 7);
end;

procedure TMegadriveMachine.RunInstructions(Count: QWord);
var
  I: QWord;
begin
  for I := 1 to Count do RunInstruction;
end;

procedure TMegadriveMachine.RunFrame;
begin
  FAudio.ClearSamples;
  while FVDP.MasterTime < FFrameTarget do RunInstruction;
  Inc(FFrameTarget, Int64(FLines) * VDP_LINE_CYCLES);
  Inc(FFrameNumber);
end;

procedure TMegadriveMachine.RunMasterCycles(Cycles: Int64);
var
  Target: Int64;
begin
  Target := FVDP.MasterTime + Cycles;
  while FVDP.MasterTime < Target do RunInstruction;
end;

procedure TMegadriveMachine.PulseLevel7;
begin
  FCPU.Interrupt(7);
  AdvanceMachine(FCPUBaseTime + Int64(FCPU.TimelineCycles) * 7);
end;

procedure TMegadriveMachine.SetInput(Port: Integer; Buttons: TMDButtons);
begin
  FInput.SetInput(Port, Buttons);
end;

procedure TMegadriveMachine.LoadBattery(const FileName: string);
var
  Stream: TFileStream;
  Data: TBytes;
begin
  if not FileExists(FileName) then Exit;
  Stream := TFileStream.Create(FileName, fmOpenRead);
  try
    SetLength(Data, Stream.Size);
    if Length(Data) > 0 then Stream.ReadBuffer(Data[0], Length(Data));
  finally
    Stream.Free;
  end;
  if FMapper.HasBattery then FMapper.LoadBattery(Data)
  else FCartridge.LoadBattery(Data);
end;

procedure TMegadriveMachine.SaveBattery(const FileName: string);
var
  Stream: TFileStream;
  Data: TBytes;
begin
  if FMapper.HasBattery then
  begin
    if not FMapper.Dirty then Exit;
    Data := FMapper.BatteryData;
    if Length(Data) = 0 then Exit;
    Stream := TFileStream.Create(FileName, fmCreate);
    try
      Stream.WriteBuffer(Data[0], Length(Data));
      FMapper.Dirty := False;
    finally
      Stream.Free;
    end;
  end
  else if FCartridge.SRAMDirty then
    FCartridge.SaveBattery(FileName);
end;

procedure TMegadriveMachine.SavePPM(const FileName: string);
var
  Stream: TFileStream;
  Header: AnsiString;
  I: Integer;
  Pixel: LongWord;
  RGB: array[0..2] of Byte;
begin
  Stream := TFileStream.Create(FileName, fmCreate);
  try
    Header := AnsiString(Format('P6'#10'%d %d'#10'255'#10, [FVDP.Width, FVDP.Height]));
    Stream.WriteBuffer(Header[1], Length(Header));
    { Rows are VDP_MAX_WIDTH apart whatever the display width. }
    for I := 0 to FVDP.Width * FVDP.Height - 1 do
    begin
      Pixel := FVDP.Pixels[I div FVDP.Width * VDP_MAX_WIDTH + I mod FVDP.Width];
      RGB[0] := (Pixel shr 16) and $FF;
      RGB[1] := (Pixel shr 8) and $FF;
      RGB[2] := Pixel and $FF;
      Stream.WriteBuffer(RGB, SizeOf(RGB));
    end;
  finally
    Stream.Free;
  end;
end;

procedure TMegadriveMachine.SyncMachine(S: TStateIO);
begin
  S.Section('machine');
  S.I(FMasterClock);
  S.I(FLines);
  S.I64(FZ80Time);
  S.I64(FFrameTarget);
  S.I64(FCPUBaseTime);
  S.Bool(FBusRequested);
  S.Bool(FZReset);
  S.L(FZBank);
  S.Q(FFrameNumber);
  S.I(FLastVDPLine);
  S.Block(FRAM, SizeOf(FRAM));
  S.Block(FZRAM, SizeOf(FZRAM));
  S.Block(FZ80, SizeOf(FZ80));
  FCPU.SyncState(S);
  FCartridge.SyncState(S);
  FMapper.SyncState(S);
  FVDP.SyncState(S);
  FAudio.SyncState(S);
  FInput.SyncState(S);
end;

procedure TMegadriveMachine.SyncStream(Stream: TStream; Saving: Boolean);
var
  S: TStateIO;
begin
  S := TStateIO.Create(Stream, Saving);
  try
    SyncMachine(S);
  finally
    S.Free;
  end;
end;

procedure TMegadriveMachine.SaveState(const FileName: string);
var
  Stream: TFileStream;
  Version: LongWord;
  ROMSize, Fingerprint: QWord;
begin
  Fingerprint := ROMFingerprint(FCartridge, ROMSize);
  Stream := TFileStream.Create(FileName, fmCreate);
  try
    Stream.WriteBuffer(STATE_MAGIC[1], Length(STATE_MAGIC));
    Version := STATE_VERSION;
    Stream.WriteBuffer(Version, SizeOf(Version));
    Stream.WriteBuffer(ROMSize, SizeOf(ROMSize));
    Stream.WriteBuffer(Fingerprint, SizeOf(Fingerprint));
    SyncStream(Stream, True);
  finally
    Stream.Free;
  end;
end;

procedure TMegadriveMachine.LoadState(const FileName: string);
var
  Stream: TFileStream;
  Backup: TMemoryStream;
  Magic: string;
  Version: LongWord;
  ROMSize, Fingerprint, ExpectedSize, ExpectedFingerprint: QWord;
begin
  ExpectedFingerprint := ROMFingerprint(FCartridge, ExpectedSize);
  Stream := TFileStream.Create(FileName, fmOpenRead);
  try
    SetLength(Magic, Length(STATE_MAGIC));
    Stream.ReadBuffer(Magic[1], Length(Magic));
    Stream.ReadBuffer(Version, SizeOf(Version));
    Stream.ReadBuffer(ROMSize, SizeOf(ROMSize));
    Stream.ReadBuffer(Fingerprint, SizeOf(Fingerprint));
    if Magic <> STATE_MAGIC then raise EStateError.Create('Not a Mega Drive save state');
    if Version <> STATE_VERSION then
      raise EStateError.CreateFmt('Unsupported save-state version %d', [Version]);
    if (ROMSize <> ExpectedSize) or (Fingerprint <> ExpectedFingerprint) then
      raise EStateError.Create('Save state belongs to a different ROM');
    { A damaged file must not leave the machine half loaded. }
    Backup := TMemoryStream.Create;
    try
      SyncStream(Backup, True);
      try
        SyncStream(Stream, False);
        if Stream.Position <> Stream.Size then
          raise EStateError.Create('Unexpected trailing data in save state');
      except
        Backup.Position := 0;
        SyncStream(Backup, False);
        raise;
      end;
    finally
      Backup.Free;
    end;
  finally
    Stream.Free;
  end;
end;

function TMegadriveMachine.FramesPerSecond: Double;
begin
  Result := FMasterClock / (Int64(FLines) * VDP_LINE_CYCLES);
end;

initialization
  ConstantInitialise;

end.
