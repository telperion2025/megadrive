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
  V.VRAM[$1000] := 0;
  V.VRAM[$1001] := $80;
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
  Check(V.Pixels[8 * VDP_MAX_WIDTH + 1] = VDPColour(0), 'VDP H-scroll moves the plane right');
  Check(V.Pixels[8 * VDP_MAX_WIDTH + 2] = VDPColour($000E), 'VDP per-cell H-scroll');
  Check(V.Pixels[8 * VDP_MAX_WIDTH + 4] = VDPColour($00E0), 'VDP per-cell H-scroll pixel 2');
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
  M.Write16($A11200, $0100, False);
  Check(not M.Z80InReset, 'machine Z80 reset release');
  M.Write16($A11100, $0100, False);
  Check(M.BusRequested, 'machine Z80 bus request');
  Check((M.Read8($A11100, False) and 1) = 0, 'machine Z80 bus granted');
  M.Write8($A00000, $55, False);
  Check(M.Read8($A00000, False) = $55, 'machine Z80 RAM access');
  M.Write16($A11100, $0000, False);
  Check(not M.BusRequested, 'machine Z80 bus release');
  M.Write8($A11100, 1, False);
  Check(M.BusRequested, 'machine Z80 byte bus request');
  M.Write8($A11100, 0, False);
  Check(not M.BusRequested, 'machine Z80 byte bus release');
  M.Free;
end;

procedure PutWord(V: TMegadriveVDP; Address: Integer; Value: Word);
begin
  V.VRAM[Address] := Value shr 8;
  V.VRAM[Address + 1] := Value and $FF;
end;

{ H40, plane A $C000, window $B000, sprites $B800, H-scroll $FC00, 64x32 cells.
  Tiles 1 and 2 are solid colours 1 and 2. }
function NewScreen: TMegadriveVDP;
var
  I: Integer;
begin
  Result := TMegadriveVDP.Create;
  SetRegister(Result, 1, $44);
  SetRegister(Result, 2, $30);
  SetRegister(Result, 3, $2C);
  SetRegister(Result, 4, 7);
  SetRegister(Result, 5, $5C);
  SetRegister(Result, 12, $81);
  SetRegister(Result, 13, $3F);
  SetRegister(Result, 15, 2);
  SetRegister(Result, 16, 1);
  SetAddress(Result, 0, 3);
  Result.WriteData(0);
  Result.WriteData($000E);
  Result.WriteData($00E0);
  for I := 0 to 31 do
  begin
    Result.VRAM[$20 + I] := $11;
    Result.VRAM[$40 + I] := $22;
  end;
end;

function PixelIs(V: TMegadriveVDP; X, Y: Integer; Colour: Word): Boolean;
begin
  Result := V.Pixels[Y * VDP_MAX_WIDTH + X] = VDPColour(Colour);
end;

procedure PutSprite(V: TMegadriveVDP; Index, X, Y, Link: Integer; Pattern: Word);
begin
  PutWord(V, $B800 + Index * 8, Y + 128);
  PutWord(V, $B802 + Index * 8, Link);
  PutWord(V, $B804 + Index * 8, Pattern);
  PutWord(V, $B806 + Index * 8, X + 128);
end;

procedure TestVDPLayout;
var
  V: TMegadriveVDP;
  I: Integer;
begin
  V := NewScreen;
  PutSprite(V, 0, 100, 50, 0, 1);
  V.Advance(224 * VDP_LINE_CYCLES);
  Check(PixelIs(V, 100, 50, $000E) and PixelIs(V, 107, 57, $000E), 'sprite position');
  Check(PixelIs(V, 99, 50, 0) and PixelIs(V, 108, 50, 0) and
    PixelIs(V, 100, 49, 0) and PixelIs(V, 100, 58, 0), 'sprite edges');
  V.Free;

  V := NewScreen;
  PutSprite(V, 0, 100, 50, 1, 1);
  PutSprite(V, 1, 100, 50, 0, $8002);
  V.Advance(224 * VDP_LINE_CYCLES);
  Check(PixelIs(V, 100, 50, $000E), 'front sprite wins over a high-priority one');
  V.Free;

  V := NewScreen;
  PutSprite(V, 0, 10, 50, 1, 1);
  PutSprite(V, 1, -128, 50, 2, 1);
  PutSprite(V, 2, 100, 50, 0, 1);
  V.Advance(224 * VDP_LINE_CYCLES);
  Check(PixelIs(V, 10, 50, $000E) and PixelIs(V, 100, 50, 0), 'sprite mask');
  V.Free;

  V := NewScreen;
  PutWord(V, $C000 + 10 * 2, 1);
  PutWord(V, $FC00, 16);
  V.Advance(VDP_LINE_CYCLES);
  Check(PixelIs(V, 96, 0, $000E) and PixelIs(V, 80, 0, 0), 'positive H-scroll moves right');
  V.Free;

  V := NewScreen;
  PutWord(V, $C000 + (64 + 2) * 2, 1);
  SetRegister(V, 11, 4);
  V.VSRAM[2] := 8;
  PutWord(V, $FC00, 8);
  V.Advance(VDP_LINE_CYCLES);
  Check(PixelIs(V, 24, 0, $000E), 'column V-scroll follows the screen column');
  V.Free;

  V := NewScreen;
  for I := 0 to 63 do
  begin
    PutWord(V, $B000 + I * 2, 1);
    PutWord(V, $B000 + (64 * 4 + I) * 2, 1);
    PutWord(V, $C000 + I * 2, 2);
    PutWord(V, $C000 + (64 * 4 + I) * 2, 2);
  end;
  SetRegister(V, 18, 4);
  V.Advance(224 * VDP_LINE_CYCLES);
  Check(PixelIs(V, 0, 0, $000E) and PixelIs(V, 319, 0, $000E), 'window top rows');
  Check(PixelIs(V, 0, 32, $00E0), 'plane A below the window');
  V.Free;

  V := NewScreen;
  for I := 0 to 63 do
  begin
    PutWord(V, $B000 + I * 2, 1);
    PutWord(V, $C000 + I * 2, 2);
  end;
  SetRegister(V, 17, $80 or 15);
  V.Advance(VDP_LINE_CYCLES);
  Check(PixelIs(V, 239, 0, $00E0) and PixelIs(V, 240, 0, $000E), 'window right columns');
  V.Free;
end;

procedure TestVDPStatus;
var
  V: TMegadriveVDP;
  I, Blank: Integer;
begin
  V := NewScreen;
  Check((V.ReadControl and VDP_STATUS_FIFO_EMPTY) <> 0, 'status FIFO empty');
  V.WriteControl($4000);
  V.ReadControl;
  SetRegister(V, 15, 4);
  SetAddress(V, 0, 1);
  V.WriteData($1111);
  V.WriteData($2222);
  Check(V.VRAM[4] = $22, 'status read cancels a half-written command');
  Blank := 0;
  for I := 1 to VDP_LINE_CYCLES do
  begin
    if (V.ReadControl and VDP_STATUS_HBLANK) <> 0 then Inc(Blank);
    V.Advance(1);
  end;
  Check(Blank = VDP_HBLANK_END, 'H-blank length');
  V.Free;

  V := NewScreen;
  SetRegister(V, 0, $14);
  SetRegister(V, 10, 1);
  V.Advance(261 * VDP_LINE_CYCLES);
  V.Acknowledge(4);
  V.Acknowledge(6);
  V.Advance(2 * VDP_LINE_CYCLES);
  Check(V.InterruptLevel = 0, 'H-interrupt waits for its line count');
  V.Advance(VDP_LINE_CYCLES);
  Check(V.InterruptLevel = 4, 'H-interrupt at the end of line 1');
  V.Free;

  V := NewScreen;
  SetRegister(V, 1, $54);
  SetRegister(V, 19, 2);
  SetRegister(V, 20, 0);
  SetRegister(V, 21, 0);
  SetRegister(V, 22, 3);
  SetRegister(V, 23, $80);
  SetAddress(V, $100, $21);
  V.WriteData($AB12);
  Check((V.VRAM[$100] = $AB) and (V.VRAM[$101] = $12) and (V.VRAM[$102] = 0) and
    (V.VRAM[$103] = $AB) and (V.VRAM[$105] = $AB) and (V.VRAM[$107] = 0),
    'DMA fill writes the word, then its high byte');
  V.Free;
end;

procedure TestBankedSRAMAndRegion;
var
  Data: TBytes;
  M: TMegadriveMachine;

  function RegionOf(const Text: string): TMDRegion;
  var
    ROM: TMDCartridge;
    I: Integer;
  begin
    for I := 0 to 15 do Data[$1F0 + I] := Ord(' ');
    for I := 1 to Length(Text) do Data[$1EF + I] := Ord(Text[I]);
    ROM := TMDCartridge.Create(Data, '.bin');
    Result := ROM.Region;
    ROM.Free;
  end;

begin
  BuildBootROM(Data);
  Check(RegionOf('JUE') = USA, 'JUE runs as NTSC USA');
  Check(RegionOf('J') = Japan, 'J region');
  Check(RegionOf('E') = Europe, 'E region');
  Check(RegionOf('4') = USA, 'hexadecimal region 4');
  Check(RegionOf('8') = Europe, 'hexadecimal region 8');
  SetLength(Data, $300000);
  FillChar(Data[$200000], $100000, $77);
  Data[$1B0] := $52; Data[$1B1] := $41; Data[$1B2] := $F8; Data[$1B3] := $20;
  Data[$1B5] := $20; Data[$1B7] := $01; Data[$1B9] := $20; Data[$1BA] := $3F; Data[$1BB] := $FF;
  M := TMegadriveMachine.Create(TMDCartridge.Create(Data, '.bin'));
  Check(M.Read16($200000, False) = $7777, 'ROM visible until SRAM is enabled');
  M.Write8($A130F1, 1, False);
  M.Write8($200001, $42, False);
  Check(M.Read8($200001, False) = $42, 'SRAM visible when enabled');
  M.Write8($A130F1, 3, False);
  M.Write8($200001, $99, False);
  Check(M.Read8($200001, False) = $42, 'SRAM write protection');
  M.Write8($A130F1, 0, False);
  Check(M.Read16($200000, False) = $7777, 'ROM visible again');
  M.Free;
end;

{ Runs a 68000 program for some frames; True if it reached its final store. }
function BootReaches(const Code: array of Word): Boolean;
const
  Tail: array[0..4] of Word = ($33FC, $1234, $00FF, $0000, $60FE);
var
  Data: TBytes;
  M: TMegadriveMachine;
  I, PC: Integer;
  W: Word;
begin
  BuildBootROM(Data);
  PC := $200;
  for I := 0 to Length(Code) + High(Tail) do
  begin
    if I < Length(Code) then W := Code[I] else W := Tail[I - Length(Code)];
    Data[PC] := W shr 8;
    Data[PC + 1] := W and $FF;
    Inc(PC, 2);
  end;
  M := TMegadriveMachine.Create(TMDCartridge.Create(Data, '.bin'));
  for I := 1 to 3 do M.RunFrame;
  Result := M.Read16($FF0000, False) = $1234;
  M.Free;
end;

procedure TestBootSequences;
begin
  { move.w #$100,$A11100; move.w #$100,$A11200; wait: btst #0,$A11100; bne wait }
  Check(BootReaches([$33FC, $0100, $00A1, $1100, $33FC, $0100, $00A1, $1200,
    $0839, $0000, $00A1, $1100, $66F6]), 'boot: word Z80 bus request');
  Check(BootReaches([$13FC, $0001, $00A1, $1100, $13FC, $0001, $00A1, $1200,
    $0839, $0000, $00A1, $1100, $66F6]), 'boot: byte Z80 bus request');
  { wait: move.w $C00004,d0; btst #9,d0; beq wait }
  Check(BootReaches([$3039, $00C0, $0004, $0800, $0009, $67F4]), 'boot: FIFO empty wait');
  { wait for V-blank to start, then to end }
  Check(BootReaches([$33FC, $8144, $00C0, $0004, $3039, $00C0, $0004, $0800, $0003, $67F4,
    $3039, $00C0, $0004, $0800, $0003, $66F4]), 'boot: V-blank wait');
end;

procedure TestZ80PSG;
const
  { ld a,$90; ld ($7F11),a; jr $ }
  Code: array[0..6] of Byte = ($3E, $90, $32, $11, $7F, $18, $FE);
var
  Data: TBytes;
  M: TMegadriveMachine;
  I: Integer;
begin
  BuildBootROM(Data);
  M := TMegadriveMachine.Create(TMDCartridge.Create(Data, '.bin'));
  M.Write16($A11100, $0100, False);
  M.Write16($A11200, $0100, False);
  for I := 0 to High(Code) do M.Write8($A00000 + I, Code[I], False);
  Check(M.Audio.PSG.State.Tones[0].Attenuation = 15, 'PSG silent at reset');
  M.Write16($A11100, 0, False);
  M.RunFrame;
  Check(M.Audio.PSG.State.Tones[0].Attenuation = 0, 'Z80 PSG write at $7F11');
  M.Write16($C00004, $8F01, False);
  M.Write16($C00004, $4000, False);
  M.Write16($C00004, $0000, False);
  M.Write8($C00000, $AB, False);
  Check((M.VDP.VRAM[0] = $AB) and (M.VDP.VRAM[1] = $AB), 'VDP byte write fills both lanes');
  M.Free;
end;

procedure TestShadowHighlight;
var
  V: TMegadriveVDP;
begin
  V := NewScreen;
  SetRegister(V, 12, $89);
  SetAddress(V, $3E * 2, 3);
  PutWord(V, $C000, 1);            { low-priority plane: shadowed }
  PutWord(V, $C002, $8001);        { high-priority plane: normal }
  PutWord(V, $C004, $8001);
  PutWord(V, $C006, 1);
  FillChar(V.VRAM[$60], 32, $EE);  { tile 3: highlight operator in palette 3 }
  PutSprite(V, 0, 16, 0, 1, $E003);
  PutSprite(V, 1, 24, 0, 2, 2);
  PutSprite(V, 2, 32, 0, 0, $8002);
  V.Advance(VDP_LINE_CYCLES);
  Check(V.Pixels[0] = $FF770000, 'shadowed plane');
  Check(V.Pixels[8] = $FFEE0000, 'high-priority plane is normal');
  Check(V.Pixels[16] = $FFF78080, 'highlight operator');
  Check(V.Pixels[24] = $FF007700, 'low-priority sprite is shadowed');
  Check(V.Pixels[32] = $FF00EE00, 'high-priority sprite is normal');
  V.Free;
end;

procedure TestDMAStall;
var
  Data: TBytes;
  M: TMegadriveMachine;
  Before: Int64;
begin
  BuildBootROM(Data);
  M := TMegadriveMachine.Create(TMDCartridge.Create(Data, '.bin'));
  M.Write16($C00004, $8114, False);
  M.Write16($C00004, $8F02, False);
  M.Write16($C00004, $9400, False);
  M.Write16($C00004, $93A7, False);   { 167 words, display off: two H32 lines }
  M.Write16($C00004, $9500, False);
  M.Write16($C00004, $9600, False);
  M.Write16($C00004, $9700, False);
  M.Write16($C00004, $4000, False);
  Before := M.VDP.MasterTime;
  M.Write16($C00004, $0080, False);
  M.RunInstruction;
  Check((M.VDP.MasterTime - Before >= 2 * VDP_LINE_CYCLES - 100) and
    (M.VDP.MasterTime - Before <= 2 * VDP_LINE_CYCLES + 300), 'DMA stalls the 68000');
  M.Free;
end;

procedure TestDamagedState;
var
  Data: TBytes;
  M: TMegadriveMachine;
  StateFile: string;
  F: TFileStream;
  Raised: Boolean;
begin
  StateFile := GetTempFileName('', 'mdstate');
  BuildBootROM(Data);
  M := TMegadriveMachine.Create(TMDCartridge.Create(Data, '.bin'));
  try
    M.SaveState(StateFile);
    F := TFileStream.Create(StateFile, fmOpenReadWrite);
    F.Size := F.Size - 1000;
    F.Free;
    M.RunFrame;
    M.RunFrame;
    M.Write16($FF0000, $5A5A, False);
    Raised := False;
    try
      M.LoadState(StateFile);
    except
      on Exception do Raised := True;
    end;
    Check(Raised, 'damaged save state is refused');
    Check((M.FrameNumber = 2) and (M.Read16($FF0000, False) = $5A5A),
      'damaged save state leaves the machine alone');
  finally
    M.Free;
    DeleteFile(StateFile);
  end;
end;

{ A V-blank handler counts frames while the main loop sleeps in STOP, then a
  TAS on work RAM must read without writing back. }
procedure TestInterruptProgram;
const
  Main: array[0..19] of Word = (
    $33FC, $8164, $00C0, $0004,        { move.w #$8164,$C00004: display, V-int }
    $4E72, $2000,                      { stop #$2000 }
    $0C79, $0005, $00FF, $0000,        { cmpi.w #5,$FF0000 }
    $66F2,                             { bne stop }
    $4AF9, $00FF, $0002,               { tas $FF0002 }
    $33FC, $1234, $00FF, $0004,        { move.w #$1234,$FF0004 }
    $60FE, $4E71);
  Handler: array[0..3] of Word = ($5279, $00FF, $0000, $4E73);
var
  Data: TBytes;
  M: TMegadriveMachine;
  I: Integer;
begin
  BuildBootROM(Data);
  for I := 0 to High(Main) do
  begin
    Data[$200 + I * 2] := Main[I] shr 8;
    Data[$201 + I * 2] := Main[I] and $FF;
  end;
  for I := 0 to High(Handler) do
  begin
    Data[$400 + I * 2] := Handler[I] shr 8;
    Data[$401 + I * 2] := Handler[I] and $FF;
  end;
  Data[$78] := 0; Data[$79] := 0; Data[$7A] := 4; Data[$7B] := 0;
  M := TMegadriveMachine.Create(TMDCartridge.Create(Data, '.bin'));
  for I := 1 to 4 do M.RunFrame;
  Check(M.Read16($FF0000, False) = 4, 'one V-interrupt a frame');
  for I := 1 to 3 do M.RunFrame;
  Check(M.Read16($FF0004, False) = $1234, 'STOP wakes on V-interrupt');
  Check(M.Read16($FF0002, False) = 0, 'TAS does not write back');
  M.Free;
end;

procedure TestNarrowCapture;
var
  Data: TBytes;
  M: TMegadriveMachine;
  FileName: string;
  F: TFileStream;
  RGB: array[0..2] of Byte;
begin
  FileName := GetTempFileName('', 'ppm');
  BuildBootROM(Data);
  SetLength(Data, Length(Data) + 1);
  M := TMegadriveMachine.Create(TMDCartridge.Create(Data, '.bin'));
  try
    Check(Length(M.Cartridge.Data) = $10002, 'odd ROM length is padded');
    M.RunFrame;
    M.VDP.Pixels[VDP_MAX_WIDTH] := $FF123456;
    M.SavePPM(FileName);
    F := TFileStream.Create(FileName, fmOpenRead);
    F.Position := F.Size - (223 * 256) * 3;
    F.ReadBuffer(RGB, 3);
    F.Free;
    Check((RGB[0] = $12) and (RGB[1] = $34) and (RGB[2] = $56), 'H32 capture row stride');
  finally
    M.Free;
    DeleteFile(FileName);
  end;
end;

procedure TestHVCounter;
var
  V: TMegadriveVDP;
begin
  V := NewScreen;
  V.Advance(VDP_HBLANK_END);
  Check(V.ReadHV = 0, 'HV counter at the first pixel');
  V.Advance(VDP_LINE_CYCLES - 1);
  Check(V.ReadHV = $01FF, 'H counter ends at $FF');
  V.Advance(1 + 233 * VDP_LINE_CYCLES);
  Check(V.ReadHV = $EA00, 'V counter before its NTSC jump');
  V.Advance(VDP_LINE_CYCLES);
  Check(V.ReadHV = $E500, 'V counter after its NTSC jump');
  V.Free;
end;

procedure TestInterlace;
var
  V: TMegadriveVDP;
begin
  V := NewScreen;
  SetRegister(V, 12, $87);
  FillChar(V.VRAM[$40], 32, $11);     { 8x16 pattern 1: colour 1 over colour 2 }
  FillChar(V.VRAM[$60], 32, $22);
  PutWord(V, $C000, 1);
  PutSprite(V, 0, 100, 128 + 21, 0, 1);  { sprite Y starts at 256 here }
  V.Advance(224 * VDP_LINE_CYCLES);
  Check((V.ReadControl and VDP_STATUS_VBLANK) <> 0, 'interlace reaches V-blank');
  Check(V.Height = 448, 'interlace height');
  Check(PixelIs(V, 0, 7, $000E) and PixelIs(V, 0, 8, $00E0) and
    PixelIs(V, 0, 15, $00E0) and PixelIs(V, 0, 16, 0), 'interlace 8x16 plane pattern');
  Check(PixelIs(V, 100, 20, 0) and PixelIs(V, 100, 21, $000E) and
    PixelIs(V, 100, 36, $00E0) and PixelIs(V, 100, 37, 0), 'interlace sprite');
  V.Free;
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
  Run('VDP layout', @TestVDPLayout);
  Run('VDP status', @TestVDPStatus);
  Run('SRAM banking/region', @TestBankedSRAMAndRegion);
  Run('boot sequences', @TestBootSequences);
  Run('Z80 PSG', @TestZ80PSG);
  Run('shadow/highlight', @TestShadowHighlight);
  Run('DMA stall', @TestDMAStall);
  Run('damaged state', @TestDamagedState);
  Run('interrupt program', @TestInterruptProgram);
  Run('H32 capture', @TestNarrowCapture);
  Run('HV counter', @TestHVCounter);
  Run('interlace', @TestInterlace);
  Run('save state', @TestSaveState);
  if Failures = 0 then WriteLn(Format('runtests: all %d checks passed', [Checks]))
  else
  begin
    WriteLn(Format('runtests: %d of %d checks failed', [Failures, Checks]));
    Halt(1);
  end;
end.
