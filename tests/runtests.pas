program RunTests;

{$mode objfpc}{$H+}{$Q-}{$R-}

uses
  SysUtils, Classes, Math, m68k_bcd, cartridge, mapper, vdp, input, audio,
  MD.Z80, machine, bootrom;

var
  Checks, Failures: Integer;
  ZMem: array[0..65535] of Byte;

procedure Check(Condition: Boolean; const Name: string);
begin
  Inc(Checks);
  if not Condition then
  begin
    Inc(Failures);
    WriteLn('FAIL: ', Name);
  end;
end;

function BCDValue(Value: Integer): Integer;
begin
  Result := (Value div 10) * 16 + Value mod 10;
end;

function DecimalValue(Value: Integer): Integer;
begin
  Result := (Value shr 4) * 10 + Value and $F;
end;

procedure TestBCD;
var
  Dst, Src, X, Decimal, Expected: Integer;
  IsAdd, C, V: Boolean;
  Result: LongWord;
begin
  for Dst := 0 to $99 do
  begin
    if not IsPackedBcd(Dst) then Continue;
    for Src := 0 to $99 do
    begin
      if not IsPackedBcd(Src) then Continue;
      for X := 0 to 1 do
        for IsAdd := False to True do
        begin
          Result := PacifistBcd(Dst, Src, IsAdd, X <> 0, C, V);
          if IsAdd then
          begin
            Decimal := DecimalValue(Dst) + DecimalValue(Src) + X;
            Check(C = (Decimal > 99), 'ABCD carry');
            if Decimal > 99 then Dec(Decimal, 100);
          end
          else
          begin
            Decimal := DecimalValue(Dst) - DecimalValue(Src) - X;
            Check(C = (Decimal < 0), 'SBCD carry');
            if Decimal < 0 then Inc(Decimal, 100);
          end;
          Expected := BCDValue(Decimal);
          Check(Result = LongWord(Expected), Format('BCD %02x %02x %d %s', [Dst, Src, X, BoolToStr(IsAdd, True)]));
        end;
    end;
  end;
end;

procedure TestCartridge;
var
  Data, SMD, Battery: TBytes;
  Cart: TMDCartridge;
  Block, I, Source: Integer;
begin
  SetLength(Data, $10000);
  FillChar(Data[0], Length(Data), 0);
  Data[$100] := Ord('S'); Data[$101] := Ord('E'); Data[$102] := Ord('G'); Data[$103] := Ord('A');
  Data[$150] := Ord('T'); Data[$151] := Ord('E'); Data[$152] := Ord('S'); Data[$153] := Ord('T');
  Data[$1F0] := Ord('E');
  Data[$1B0] := $52; Data[$1B1] := $41;
  Data[$1B4] := $00; Data[$1B5] := $20; Data[$1B6] := $00; Data[$1B7] := $00;
  Data[$1B8] := $00; Data[$1B9] := $20; Data[$1BA] := $0F; Data[$1BB] := $FF;
  Cart := TMDCartridge.Create(Data, '.bin');
  Check(Cart.ValidHeader, 'cartridge SEGA header');
  Check(Cart.Region = Europe, 'cartridge region');
  Check(Cart.Title = 'TEST', 'cartridge title');
  Cart.WriteSRAM($200010, $66);
  Check(Cart.ReadSRAM($200010) = $66, 'cartridge SRAM read/write');
  Battery := Cart.BatteryData;
  Check(Length(Battery) = 4096, 'cartridge SRAM size');
  Cart.Free;

  SetLength(SMD, 512 + Length(Data));
  FillChar(SMD[0], Length(SMD), 0);
  for Block := 0 to Length(Data) div SMD_BLOCK_SIZE - 1 do
  begin
    Source := 512 + Block * SMD_BLOCK_SIZE;
    for I := 0 to SMD_HALF_BLOCK_SIZE - 1 do
    begin
      SMD[Source + SMD_HALF_BLOCK_SIZE + I] := Data[Block * SMD_BLOCK_SIZE + I * 2];
      SMD[Source + I] := Data[Block * SMD_BLOCK_SIZE + I * 2 + 1];
    end;
  end;
  Cart := TMDCartridge.Create(SMD, '.smd');
  Check(Cart.ValidHeader, 'SMD header');
  Check(Length(Cart.Data) = Length(Data), 'SMD size');
  Check(CompareMem(@Cart.Data[0], @Data[0], Length(Data)), 'SMD deinterleave');
  Cart.Free;
end;

procedure TestMapper;
var
  Data: TBytes;
  Cart: TMDCartridge;
  Map: TMDMapper;
  Value: Word;
begin
  SetLength(Data, $100000);
  FillChar(Data[0], Length(Data), 0);
  Data[$100] := Ord('S'); Data[$101] := Ord('E'); Data[$102] := Ord('G'); Data[$103] := Ord('A');
  Data[$104] := Ord(' '); Data[$105] := Ord('S'); Data[$106] := Ord('S'); Data[$107] := Ord('F');
  Data[$80000] := $12; Data[$80001] := $34;
  Cart := TMDCartridge.Create(Data, '.bin');
  Map := TMDMapper.Create(Cart);
  Check(Map.Kind = ExtendedSSF, 'SSF mapper detection');
  Map.Write($A130F0, $0001, False, True);
  Map.Read(0, Value);
  Check(Value = $1234, 'SSF bank register');
  Map.Free;
  Cart.Free;

  Data[$180] := Ord('S'); Data[$181] := Ord('F'); Data[$182] := Ord('0');
  Data[$183] := Ord('0'); Data[$184] := Ord('1');
  Cart := TMDCartridge.Create(Data, '.bin');
  Map := TMDMapper.Create(Cart);
  Check(Map.Kind = SF001, 'SF001 mapper detection');
  Map.Write($0E00, $0080, False, True);
  Map.Write($3C0000, $0055, False, True);
  Check(Map.Dirty, 'SF001 battery dirty');
  Map.Reset;
  Check(Map.Dirty, 'mapper reset preserves battery dirty');
  Check(Map.BatteryData[0] = $55, 'mapper reset preserves battery data');
  Map.Free;
  Cart.Free;
end;

procedure SetRegister(V: TMegadriveVDP; Reg, Value: Integer);
begin
  V.WriteControl($8000 or (Reg shl 8) or Value);
end;

procedure SetAddress(V: TMegadriveVDP; Address, Code: Integer);
begin
  V.WriteControl(((Code and 3) shl 14) or (Address and $3FFF));
  V.WriteControl(((Code and $3C) shl 2) or ((Address shr 14) and 3));
end;

type
  TDMATest = class
    function ReadWord(Address: Cardinal): Word;
  end;

function TDMATest.ReadWord(Address: Cardinal): Word;
begin
  Result := $BEEF;
end;

procedure TestVDPPortsAndDMA;
var
  V: TMegadriveVDP;
  D: TDMATest;
begin
  V := TMegadriveVDP.Create;
  SetRegister(V, 1, $54);
  SetRegister(V, 15, 2);
  SetAddress(V, 0, 1);
  V.WriteData($1234);
  Check((V.VRAM[0] = $12) and (V.VRAM[1] = $34), 'VDP VRAM data write');
  SetAddress(V, 0, 0);
  Check(V.ReadData = $1234, 'VDP VRAM data read');

  SetRegister(V, 1, $54);
  SetRegister(V, 15, 1);
  SetRegister(V, 19, 4);
  SetRegister(V, 20, 0);
  SetRegister(V, 23, $80);
  SetAddress(V, $100, $21);
  V.WriteData($ABAB);
  Check((V.VRAM[$100] = $AB) and (V.VRAM[$101] = $AB) and
    (V.VRAM[$102] = $AB) and (V.VRAM[$103] = $AB), 'VDP DMA fill');

  D := TDMATest.Create;
  V.OnReadWord := @D.ReadWord;
  SetRegister(V, 15, 2);
  SetRegister(V, 19, 1);
  SetRegister(V, 21, 0);
  SetRegister(V, 22, 0);
  SetRegister(V, 23, 0);
  SetAddress(V, $200, $21);
  Check((V.VRAM[$200] = $BE) and (V.VRAM[$201] = $EF), 'VDP memory DMA');

  V.VRAM[$300] := $56;
  V.VRAM[$301] := $78;
  SetRegister(V, 15, 1);
  SetRegister(V, 19, 2);
  SetRegister(V, 21, 0);
  SetRegister(V, 22, 3);
  SetRegister(V, 23, $C0);
  SetAddress(V, $400, $21);
  Check((V.VRAM[$400] = $56) and (V.VRAM[$401] = $78), 'VDP copy DMA');
  D.Free;
  V.Free;
end;

procedure InitialiseRenderVDP(V: TMegadriveVDP);
var
  I: Integer;
begin
  SetRegister(V, 1, $44);
  SetRegister(V, 2, 0);
  SetRegister(V, 4, 7);
  SetRegister(V, 7, 0);
  SetRegister(V, 12, 0);
  SetRegister(V, 13, $3F);
  SetRegister(V, 15, 2);
  SetAddress(V, 0, 3);
  V.WriteData(0);
  V.WriteData($000E);
  V.WriteData($00E0);
  V.WriteData($0E00);
  V.VRAM[0] := 0;
  V.VRAM[1] := 1;
  for I := 0 to 7 do
  begin
    V.VRAM[$20 + I * 4] := $11;
    V.VRAM[$21 + I * 4] := $22;
    V.VRAM[$22 + I * 4] := $33;
    V.VRAM[$23 + I * 4] := $44;
  end;
end;

procedure TestVDPRender;
var
  V: TMegadriveVDP;
begin
  V := TMegadriveVDP.Create;
  InitialiseRenderVDP(V);
  V.Advance(1710);
  Check(V.Pixels[0] = VDPColour($000E), 'VDP plane pixel 0');
  Check(V.Pixels[1] = VDPColour($000E), 'VDP plane pixel 1');
  Check(V.Pixels[2] = VDPColour($00E0), 'VDP plane pixel 2');
  Check(V.Pixels[3] = VDPColour($00E0), 'VDP plane pixel 3');
  V.Free;

  V := TMegadriveVDP.Create;
  InitialiseRenderVDP(V);
  SetRegister(V, 5, 8);
  V.VRAM[0] := 0;
  V.VRAM[1] := 0;
  V.VRAM[$1000] := $80;
  V.VRAM[$1001] := 0;
  V.VRAM[$1002] := 0;
  V.VRAM[$1003] := 0;
  V.VRAM[$1004] := 0;
  V.VRAM[$1005] := 1;
  V.VRAM[$1006] := 0;
  V.VRAM[$1007] := $80;
  V.Advance(1710);
  Check(V.Pixels[0] = VDPColour($000E), 'VDP sprite pixel');
  V.Free;

  V := TMegadriveVDP.Create;
  InitialiseRenderVDP(V);
  SetRegister(V, 11, 2);
  V.VRAM[$40] := 0;
  V.VRAM[$41] := 1;
  V.VRAM[$FC20] := 0;
  V.VRAM[$FC21] := 2;
  V.Advance(8 * VDP_LINE_CYCLES + 1710);
  Check(V.Pixels[8 * VDP_MAX_WIDTH] = VDPColour($00E0), 'VDP per-cell H-scroll');
  V.Free;
end;

procedure TestInput;
var
  I: TMDInput;
  Value: Byte;
begin
  I := TMDInput.Create;
  I.SetInput(1, [Up, A]);
  Value := I.ReadPad(1);
  Check((Value and 1) = 0, 'controller up active low');
  Check((Value and $10) <> 0, 'controller B released');
  I.WriteIO(4, $40);
  I.WriteIO(1, 0);
  Value := I.ReadPad(1);
  Check((Value and $10) = 0, 'controller A active low');
  Check((Value and 1) = 0, 'controller up with TH low');
  I.Free;
end;

function Z80Read(UserData: Pointer; Address: Cardinal): Cardinal;
begin
  Result := ZMem[Address and $FFFF];
end;

procedure Z80Write(UserData: Pointer; Address, Value: Cardinal);
begin
  ZMem[Address and $FFFF] := Value and $FF;
end;

procedure TestZ80;
var
  State: TZ80State;
  Callbacks: TZ80ReadAndWriteCallbacks;
begin
  FillChar(ZMem, SizeOf(ZMem), 0);
  ZMem[0] := $3E; ZMem[1] := $42;
  ZMem[2] := $C6; ZMem[3] := $01;
  ZMem[4] := $32; ZMem[5] := $00; ZMem[6] := $20;
  ZMem[7] := $76;
  ConstantInitialise;
  Z80StateInitialise(State);
  Z80Reset(State);
  FillChar(Callbacks, SizeOf(Callbacks), 0);
  Callbacks.ReadCallback := @Z80Read;
  Callbacks.WriteCallback := @Z80Write;
  Callbacks.PortReadCallback := @Z80Read;
  Callbacks.PortWriteCallback := @Z80Write;
  Z80DoInstruction(State, Callbacks);
  Z80DoInstruction(State, Callbacks);
  Z80DoInstruction(State, Callbacks);
  Check(ZMem[$2000] = $43, 'Z80 LD/ADD/store program');
  Check(State.ProgramCounter = 7, 'Z80 program counter');
end;

procedure TestAudio;
var
  A: TMegadriveAudio;
  I, Nonzero: Integer;
begin
  A := TMegadriveAudio.Create;
  A.WritePSG($81);
  A.WritePSG($00);
  A.WritePSG($90);
  A.Advance(A.MasterClock div 10);
  Nonzero := 0;
  for I := 0 to A.SampleFrames * 2 - 1 do
    if A.Samples[I] <> 0 then Inc(Nonzero);
  Check(A.SampleFrames > 1000, 'audio sample count');
  Check(Nonzero > 0, 'PSG audible output');
  A.Free;
end;

type
  TTimingMachine = class(TMegadriveMachine)
  public
    MonitorReads: Boolean;
    ReadCount: Integer;
    FirstReadTime: Int64;
    function Read16(Addr: LongWord; Sup: Boolean): Word; override;
  end;

function TTimingMachine.Read16(Addr: LongWord; Sup: Boolean): Word;
begin
  if MonitorReads then
  begin
    if ReadCount = 0 then FirstReadTime := VDP.MasterTime;
    Inc(ReadCount);
  end;
  Result := inherited Read16(Addr, Sup);
end;

procedure TestMachineEventClock;
var
  Data: TBytes;
  ROM: TMDCartridge;
  M: TTimingMachine;
begin
  BuildBootROM(Data);
  Data[$200] := $4E;
  Data[$201] := $71;
  Data[$202] := $60;
  Data[$203] := $FE;
  ROM := TMDCartridge.Create(Data, '.bin');
  M := TTimingMachine.Create(ROM);
  try
    M.MonitorReads := True;
    M.RunInstruction;
    Check(M.ReadCount > 0, 'machine event read observed');
    Check(M.FirstReadTime = 0, 'machine read uses event-start clock');
    Check(M.CPU.LastTimelineCycles = 4, 'machine NOP timeline');
    Check(M.VDP.MasterTime = 28, 'machine advances to instruction end');
  finally
    M.Free;
  end;
end;

procedure TestMachine;
var
  Data: TBytes;
  ROM: TMDCartridge;
  M: TMegadriveMachine;
begin
  BuildBootROM(Data);
  ROM := TMDCartridge.Create(Data, '.bin');
  M := TMegadriveMachine.Create(ROM);
  M.RunFrame;
  M.RunFrame;
  Check(M.FrameNumber = 2, 'machine frame count');
  Check(not M.CPU.Halted, 'machine CPU running');
  Check(M.VDP.Pixels[0] = VDPColour($000E), 'machine CPU/VDP pixel 0');
  Check(M.VDP.Pixels[2] = VDPColour($00E0), 'machine CPU/VDP pixel 2');
  Check(M.Audio.SampleFrames > 0, 'machine audio frames');
  M.Write16($A11200, $0001, False);
  M.Write16($A11100, $0000, False);
  M.Write8($A00000, $55, False);
  Check(M.Read8($A00000, False) = $55, 'machine Z80 bus request');
  M.Write16($A11100, $0001, False);
  M.Free;
end;

procedure TestSaveState;
var
  Data: TBytes;
  ROM: TMDCartridge;
  M: TMegadriveMachine;
  StateFile: string;
  ExpectedPC: LongWord;
  SavedTime, ExpectedTime: Int64;
  ExpectedFrame: QWord;
  ExpectedPixel: LongWord;
  ExpectedSamples: Integer;
  ExpectedZ80PC: Word;
begin
  StateFile := GetTempFileName('', 'mdstate');
  BuildBootROM(Data);
  ROM := TMDCartridge.Create(Data, '.bin');
  M := TMegadriveMachine.Create(ROM);
  try
    M.RunFrame;
    M.RunFrame;
    SavedTime := M.VDP.MasterTime;
    M.SaveState(StateFile);
    M.RunFrame;
    ExpectedPC := M.CPU.PC;
    ExpectedTime := M.VDP.MasterTime;
    ExpectedFrame := M.FrameNumber;
    ExpectedPixel := M.VDP.Pixels[0];
    ExpectedSamples := M.Audio.SampleFrames;
    ExpectedZ80PC := M.Z80.ProgramCounter;
    M.LoadState(StateFile);
    Check(M.FrameNumber = 2, 'save-state frame restore');
    Check(M.VDP.MasterTime = SavedTime, 'save-state clock restore');
    M.RunFrame;
    Check(M.CPU.PC = ExpectedPC, 'save-state deterministic CPU');
    Check(M.VDP.MasterTime = ExpectedTime, 'save-state deterministic clock');
    Check(M.FrameNumber = ExpectedFrame, 'save-state deterministic frame');
    Check(M.VDP.Pixels[0] = ExpectedPixel, 'save-state deterministic VDP');
    Check(M.Audio.SampleFrames = ExpectedSamples, 'save-state deterministic audio');
    Check(M.Z80.ProgramCounter = ExpectedZ80PC, 'save-state deterministic Z80');
  finally
    M.Free;
    DeleteFile(StateFile);
  end;
end;

type
  TTestProc = procedure;

procedure Run(const Name: string; Test: TTestProc);
begin
  try
    Test;
  except
    on E: Exception do Check(False, Name + ': ' + E.ClassName + ': ' + E.Message);
  end;
end;

begin
  Checks := 0;
  Failures := 0;
  Run('BCD', @TestBCD);
  Run('cartridge', @TestCartridge);
  Run('mapper', @TestMapper);
  Run('VDP ports/DMA', @TestVDPPortsAndDMA);
  Run('VDP render', @TestVDPRender);
  Run('input', @TestInput);
  Run('Z80', @TestZ80);
  Run('audio', @TestAudio);
  Run('machine event clock', @TestMachineEventClock);
  Run('machine', @TestMachine);
  Run('save state', @TestSaveState);
  if Failures = 0 then WriteLn(Format('runtests: all %d checks passed', [Checks]))
  else
  begin
    WriteLn(Format('runtests: %d of %d checks failed', [Failures, Checks]));
    Halt(1);
  end;
end.
