{ Mega Drive VDP. Renderer and register model adapted from trueLMAO and RetroMul.
  Copyright (c) Kirjava and 2026 HemulGM. MIT licence.
  See third_party/licenses/trueLMAO-MIT.txt, RetroMul-MIT.txt and NOTICE. }
unit vdp;

{$mode objfpc}{$H+}{$Q-}{$R-}

interface

uses
  SysUtils, savestate;

const
  VDP_MAX_WIDTH = 320;
  VDP_MAX_HEIGHT = 480;
  VDP_LINE_CYCLES = 3420;

  VDP_STATUS_PAL = $0001;
  VDP_STATUS_DMA = $0002;
  VDP_STATUS_HBLANK = $0004;
  VDP_STATUS_VBLANK = $0008;
  VDP_STATUS_COLLISION = $0020;
  VDP_STATUS_OVERFLOW = $0040;
  VDP_STATUS_VINT = $0080;
  VDP_STATUS_FIFO_EMPTY = $0200;

  { Each line starts with horizontal blanking; active display follows. }
  VDP_HBLANK_END = 860;
  VDP_RENDER_CYCLE = 1710;

type
  TVDPReadWord = function(Address: Cardinal): Word of object;
  TVDPPixels = array of LongWord;

  TMegadriveVDP = class
  private
    FRegs: array[0..31] of Byte;
    FStatus: Word;
    FControlAddress, FControlCode: Cardinal;
    FControlPending, FDMAFillPending: Boolean;
    FReadBuffer: Word;
    FStall: Int64;
    FLine, FLineCycle: Integer;
    FHIntCounter: Integer;
    FVIntPending, FHIntPending: Boolean;
    FRendered, FVBlankSent: Boolean;
    FFrameReady: Boolean;
    FWidth, FHeight, FLines: Integer;
    FPalette: array[0..63] of LongWord;
    FPlaneLow, FPlaneHigh, FSpriteLow, FSpriteHigh: array[0..VDP_MAX_WIDTH - 1] of Byte;
    FSpriteOccupied, FPlanePriority: array[0..VDP_MAX_WIDTH - 1] of Boolean;
    FSpriteIndices: array[0..79] of Byte;
    FSpriteCount: Integer;
    procedure UpdatePalette(Index: Integer);
    function TargetWord(Address: Cardinal): Word;
    procedure WriteTargetWord(Address: Cardinal; Value: Word);
    procedure IncrementAddress;
    procedure LoadReadBuffer;
    function DMALength: Cardinal;
    procedure StartDMA;
    procedure ChargeDMA(Slots: Cardinal);
    procedure FinishDMA(SourceWord: Cardinal);
    procedure MemoryDMA;
    procedure CopyDMA;
    procedure FillDMA(Value: Word);
    function PlaneWidthCells: Integer;
    function PlaneHeightCells: Integer;
    function WindowWidthCells: Integer;
    function SpriteTableAddress: Cardinal;
    function PlaneAddress(Plane: Integer): Cardinal;
    function HScroll(Plane, Y, X: Integer): Integer;
    function VScroll(Plane, X: Integer): Integer;
    function WindowActive(X, Y: Integer): Boolean;
    function TileMetadata(Pattern, X, Y: Integer): Byte;
    procedure UpdateDimensions;
    function DoubleRows: Boolean;
    procedure RenderRow(OutputY, Y: Integer);
    procedure RenderPlane(Plane, Y: Integer);
    procedure RenderWindow(Y: Integer);
    procedure CollectSprites(Y: Integer);
    procedure RenderSprites(Y: Integer);
    procedure RenderLine(Y: Integer);
    procedure FinishLine;
    function MetadataColour(Metadata: Byte): LongWord;
    function ShadowHighlightPixel(X, Background: Integer): LongWord;
  public
    VRAM: array[0..65535] of Byte;
    CRAM: array[0..63] of Word;
    VSRAM: array[0..63] of Word;
    Pixels: TVDPPixels;
    MasterTime: Int64;
    PAL: Boolean;
    OnReadWord: TVDPReadWord;
    constructor Create;
    procedure Reset(IsPAL: Boolean);
    function ReadData: Word;
    function ReadControl: Word;
    function ReadHV: Word;
    procedure WriteData(Value: Word);
    procedure WriteControl(Value: Word);
    { Master cycles the 68000 has lost to DMA since the last call. }
    function TakeStall: Int64;
    procedure Advance(Cycles: Integer);
    function InterruptLevel: Integer;
    procedure Acknowledge(Level: Integer);
    procedure SyncState(S: TStateIO);
    property Width: Integer read FWidth;
    property Height: Integer read FHeight;
    { Displayed raster lines: Height, or half of it in double-resolution interlace. }
    function ActiveLines: Integer;
    property Line: Integer read FLine;
    property FrameReady: Boolean read FFrameReady;
    property Status: Word read FStatus;
  end;

function VDPColour(Value: Word): LongWord;

implementation

function VDPColour(Value: Word): LongWord;
var
  R, G, B: LongWord;
begin
  Value := Value and $EEE;
  R := (Value and $F) * 17;
  G := ((Value shr 4) and $F) * 17;
  B := ((Value shr 8) and $F) * 17;
  Result := $FF000000 or (R shl 16) or (G shl 8) or B;
end;

constructor TMegadriveVDP.Create;
begin
  inherited Create;
  SetLength(Pixels, VDP_MAX_WIDTH * VDP_MAX_HEIGHT);
  Reset(False);
end;

procedure TMegadriveVDP.Reset(IsPAL: Boolean);
var
  I: Integer;
begin
  FillChar(FRegs, SizeOf(FRegs), 0);
  FillChar(VRAM, SizeOf(VRAM), 0);
  FillChar(CRAM, SizeOf(CRAM), 0);
  FillChar(VSRAM, SizeOf(VSRAM), 0);
  FillChar(Pixels[0], Length(Pixels) * SizeOf(LongWord), 0);
  PAL := IsPAL;
  FLines := 262;
  if PAL then FLines := 313;
  FStatus := VDP_STATUS_VBLANK;
  if PAL then FStatus := FStatus or VDP_STATUS_PAL;
  FControlAddress := 0;
  FControlCode := 0;
  FControlPending := False;
  FDMAFillPending := False;
  FReadBuffer := 0;
  FStall := 0;
  FLine := 0;
  FLineCycle := 0;
  MasterTime := 0;
  FHIntCounter := 0;
  FVIntPending := False;
  FHIntPending := False;
  FRendered := False;
  FVBlankSent := False;
  FFrameReady := False;
  FWidth := 256;
  FHeight := 224;
  for I := 0 to 63 do FPalette[I] := VDPColour(0);
  OnReadWord := nil;
end;

procedure TMegadriveVDP.UpdatePalette(Index: Integer);
begin
  if (Index >= 0) and (Index < 64) then FPalette[Index] := VDPColour(CRAM[Index]);
end;

function TMegadriveVDP.TargetWord(Address: Cardinal): Word;
var
  Index: Cardinal;
begin
  Address := Address and $FFFF;
  case (FControlCode shr 1) and 7 of
    0, 3, 6:
      Result := (Word(VRAM[Address]) shl 8) or VRAM[(Address + 1) and $FFFF];
    1, 4:
      begin
        Index := (Address and $7F) shr 1;
        Result := CRAM[Index];
      end;
    2:
      begin
        Index := (Address and $7F) shr 1;
        Result := VSRAM[Index];
      end;
  else
    Result := $FFFF;
  end;
end;

procedure TMegadriveVDP.WriteTargetWord(Address: Cardinal; Value: Word);
var
  Index: Cardinal;
begin
  Address := Address and $FFFF;
  case (FControlCode shr 1) and 7 of
    0, 3, 6:
      begin
        VRAM[Address] := Value shr 8;
        VRAM[(Address + 1) and $FFFF] := Value and $FF;
      end;
    1, 4:
      begin
        Index := (Address and $7F) shr 1;
        CRAM[Index] := Value and $EEE;
        UpdatePalette(Index);
      end;
    2:
      begin
        Index := (Address and $7F) shr 1;
        VSRAM[Index] := Value and $7FF;
      end;
  end;
end;

procedure TMegadriveVDP.IncrementAddress;
begin
  FControlAddress := (FControlAddress + FRegs[15]) and $FFFF;
end;

procedure TMegadriveVDP.LoadReadBuffer;
begin
  FReadBuffer := TargetWord(FControlAddress);
end;

function TMegadriveVDP.ReadData: Word;
begin
  FControlPending := False;
  Result := FReadBuffer;
  IncrementAddress;
  LoadReadBuffer;
end;

function TMegadriveVDP.ReadControl: Word;
begin
  { Reading status abandons a half-written command. Writes complete at once
    here, so the FIFO is always empty. }
  FControlPending := False;
  Result := FStatus or VDP_STATUS_FIFO_EMPTY;
  if (FRegs[1] and $40) = 0 then Result := Result or VDP_STATUS_VBLANK;
  if FLineCycle < VDP_HBLANK_END then Result := Result or VDP_STATUS_HBLANK;
  FStatus := FStatus and not (VDP_STATUS_VINT or VDP_STATUS_COLLISION or
    VDP_STATUS_OVERFLOW);
end;

function TMegadriveVDP.ReadHV: Word;
var
  V, H, Limit: Integer;
begin
  V := FLine;
  Limit := 234;
  if PAL then Limit := 258;
  if (FRegs[1] and 8) <> 0 then
    if PAL then Limit := 266
    else Limit := FLines;
  if V > Limit then Dec(V, FLines - 256);
  { H counts pairs of pixels from the start of active display and jumps
    during blanking so that it ends the line at $FF. }
  H := (FLineCycle + VDP_LINE_CYCLES - VDP_HBLANK_END) mod VDP_LINE_CYCLES;
  if FWidth = 320 then
  begin
    H := H * 210 div VDP_LINE_CYCLES;
    if H > $B6 then Inc(H, 256 - 210);
  end
  else
  begin
    H := H * 171 div VDP_LINE_CYCLES;
    if H > $93 then Inc(H, 256 - 171);
  end;
  Result := (Word(V and $FF) shl 8) or (H and $FF);
end;

function TMegadriveVDP.DMALength: Cardinal;
begin
  Result := FRegs[19] or (Cardinal(FRegs[20]) shl 8);
  if Result = 0 then Result := $10000;
end;

procedure TMegadriveVDP.ChargeDMA(Slots: Cardinal);
var
  Row, Cycle, Rate, Fit: Integer;
begin
  { Average access slots per line: few during active display, many in blanking. }
  Row := FLine;
  Cycle := FLineCycle;
  while Slots > 0 do
  begin
    if (Row >= ActiveLines) or ((FRegs[1] and $40) = 0) then
    begin
      if FWidth = 320 then Rate := 205 else Rate := 167;
    end
    else if FWidth = 320 then Rate := 18
    else Rate := 16;
    Fit := (VDP_LINE_CYCLES - Cycle) * Rate div VDP_LINE_CYCLES;
    if Slots <= Cardinal(Fit) then
    begin
      Inc(FStall, Int64(Slots) * VDP_LINE_CYCLES div Rate);
      Break;
    end;
    Dec(Slots, Fit);
    Inc(FStall, VDP_LINE_CYCLES - Cycle);
    Cycle := 0;
    Row := (Row + 1) mod FLines;
  end;
end;

function TMegadriveVDP.TakeStall: Int64;
begin
  { Whole 68000 clocks. }
  Result := (FStall + 6) div 7 * 7;
  FStall := 0;
end;

procedure TMegadriveVDP.FinishDMA(SourceWord: Cardinal);
begin
  { The length counts down to zero and the 16-bit source counter advances. }
  FRegs[19] := 0;
  FRegs[20] := 0;
  FRegs[21] := SourceWord and $FF;
  FRegs[22] := (SourceWord shr 8) and $FF;
  FStatus := FStatus and not VDP_STATUS_DMA;
  FControlCode := FControlCode and not $20;
end;

procedure TMegadriveVDP.MemoryDMA;
var
  Count, Source: Cardinal;
  Value: Word;
begin
  Count := DMALength;
  { A VRAM word takes two access slots, a CRAM or VSRAM word one. }
  if ((FControlCode shr 1) and 7) in [1, 2, 4] then ChargeDMA(Count)
  else ChargeDMA(Count * 2);
  Source := (Cardinal(FRegs[23] and $7F) shl 17) or
    (Cardinal(FRegs[22]) shl 9) or (Cardinal(FRegs[21]) shl 1);
  FStatus := FStatus or VDP_STATUS_DMA;
  while Count <> 0 do
  begin
    Value := $FFFF;
    if Assigned(OnReadWord) then Value := OnReadWord(Source);
    WriteTargetWord(FControlAddress, Value);
    IncrementAddress;
    { Only the low 16 bits of the word address count, so DMA wraps at 128 KiB. }
    Source := (Source and $FE0000) or ((Source + 2) and $1FFFF);
    Dec(Count);
  end;
  FinishDMA(Source shr 1);
end;

procedure TMegadriveVDP.CopyDMA;
var
  Count, Source: Cardinal;
  Value: Byte;
begin
  Count := DMALength;
  Source := FRegs[21] or (Cardinal(FRegs[22]) shl 8);
  FStatus := FStatus or VDP_STATUS_DMA;
  while Count <> 0 do
  begin
    Value := VRAM[Source and $FFFF];
    VRAM[FControlAddress] := Value;
    IncrementAddress;
    Source := (Source + 1) and $FFFF;
    Dec(Count);
  end;
  FinishDMA(Source);
end;

procedure TMegadriveVDP.FillDMA(Value: Word);
var
  Count: Cardinal;
begin
  Count := DMALength;
  FStatus := FStatus or VDP_STATUS_DMA;
  while Count <> 0 do
  begin
    case (FControlCode shr 1) and 7 of
      0, 3, 6:
        VRAM[(FControlAddress and $FFFF) xor 1] := Value shr 8;
    else
      WriteTargetWord(FControlAddress, Value);
    end;
    IncrementAddress;
    Dec(Count);
  end;
  FinishDMA(FRegs[21] or (Cardinal(FRegs[22]) shl 8));
end;

procedure TMegadriveVDP.StartDMA;
begin
  if (FRegs[1] and $10) = 0 then Exit;
  if (FRegs[23] and $80) = 0 then MemoryDMA
  else if (FRegs[23] and $40) = 0 then FDMAFillPending := True
  else CopyDMA;
end;

procedure TMegadriveVDP.WriteData(Value: Word);
begin
  FControlPending := False;
  if (FControlCode and 1) <> 0 then WriteTargetWord(FControlAddress, Value);
  IncrementAddress;
  if FDMAFillPending then
  begin
    FDMAFillPending := False;
    FillDMA(Value);
    Exit;
  end;
  LoadReadBuffer;
end;

procedure TMegadriveVDP.WriteControl(Value: Word);
var
  Reg, Data: Integer;
begin
  if FControlPending then
  begin
    FControlCode := (FControlCode and 3) or ((Value shr 2) and $3C);
    FControlAddress := (FControlAddress and $3FFF) or ((Value and 3) shl 14);
    FControlPending := False;
    LoadReadBuffer;
    if (FControlCode and $20) <> 0 then StartDMA;
    Exit;
  end;
  if (Value and $C000) = $8000 then
  begin
    Reg := (Value shr 8) and $1F;
    Data := Value and $FF;
    if (Reg <= 10) or ((FRegs[1] and 4) <> 0) then FRegs[Reg] := Data;
    FControlCode := 0;
    case Reg of
      1, 10, 12:
        begin
          UpdateDimensions;
        end;
    end;
    Exit;
  end;
  FControlCode := (FControlCode and $3C) or ((Value shr 14) and 3);
  FControlAddress := (FControlAddress and $C000) or (Value and $3FFF);
  FControlPending := True;
end;

function TMegadriveVDP.PlaneWidthCells: Integer;
begin
  case FRegs[16] and 3 of
    0, 2: Result := 32;
    1: Result := 64;
  else
    Result := 128;
  end;
end;

function TMegadriveVDP.PlaneHeightCells: Integer;
begin
  case (FRegs[16] shr 4) and 3 of
    0, 2: Result := 32;
    1: Result := 64;
  else
    Result := 128;
  end;
end;

function TMegadriveVDP.WindowWidthCells: Integer;
begin
  if FWidth = 320 then Result := 64
  else Result := 32;
end;

function TMegadriveVDP.SpriteTableAddress: Cardinal;
begin
  if FWidth = 320 then Result := (FRegs[5] and $7E) shl 9
  else Result := (FRegs[5] and $7F) shl 9;
end;

function TMegadriveVDP.PlaneAddress(Plane: Integer): Cardinal;
begin
  case Plane of
    0: Result := (FRegs[2] and $78) shl 10;
    1: Result := (FRegs[4] and $0F) shl 13;
  else
    if FWidth = 320 then Result := (FRegs[3] and $3C) shl 10
    else Result := (FRegs[3] and $3E) shl 10;
  end;
end;

function TMegadriveVDP.HScroll(Plane, Y, X: Integer): Integer;
var
  Address, Mode, Index: Cardinal;
begin
  Address := (Cardinal(FRegs[13] and $3F) shl 10) + Cardinal(Plane * 2);
  Mode := FRegs[11] and 3;
  Index := 0;
  case Mode of
    1: Index := Y and $07;
    2: Index := Y and $F8;
    3: Index := Y and $FF;
  end;
  Address := (Address + Index * 4) and $FFFF;
  Result := (Word(VRAM[Address]) shl 8) or VRAM[(Address + 1) and $FFFF];
  Result := Result and $3FF;
end;

function TMegadriveVDP.VScroll(Plane, X: Integer): Integer;
var
  Index: Integer;
begin
  Index := Plane;
  if (FRegs[11] and 4) <> 0 then Index := (Index + (X div 16) * 2) and 63;
  if DoubleRows then Result := VSRAM[Index] and $7FF
  else Result := VSRAM[Index] and $3FF;
end;

function TMegadriveVDP.WindowActive(X, Y: Integer): Boolean;
var
  HBoundary, VBoundary: Integer;
begin
  { The window covers a pixel if either register selects it: columns left or
    right of one boundary, or rows above or below the other. }
  HBoundary := (FRegs[17] and $1F) * 16;
  VBoundary := (FRegs[18] and $1F) * 8;
  Result := ((X >= HBoundary) = ((FRegs[17] and $80) <> 0)) or
    ((Y >= VBoundary) = ((FRegs[18] and $80) <> 0));
end;

function TMegadriveVDP.TileMetadata(Pattern, X, Y: Integer): Byte;
var
  Tile, Palette, Priority, PX, PY, Address, Colour: Integer;
begin
  Tile := Pattern and $7FF;
  Palette := (Pattern shr 13) and 3;
  Priority := Ord((Pattern and $8000) <> 0);
  PX := X and 7;
  PY := Y and 7;
  if (Pattern and $0800) <> 0 then PX := 7 - PX;
  if (Pattern and $1000) <> 0 then PY := 7 - PY;
  if DoubleRows then
  begin
    { 8x16 patterns of 64 bytes. }
    PY := Y and 15;
    if (Pattern and $1000) <> 0 then PY := 15 - PY;
    Tile := (Tile and $3FF) * 2;
  end;
  Address := Tile * 32 + PY * 4 + (PX div 2);
  Colour := VRAM[Address and $FFFF];
  if (PX and 1) = 0 then Colour := Colour shr 4
  else Colour := Colour and $F;
  Colour := Colour and $F;
  if Colour = 0 then Result := 0
  else Result := Colour or (Palette shl 4) or (Priority shl 6);
end;

function TMegadriveVDP.DoubleRows: Boolean;
begin
  Result := ((FRegs[12] shr 1) and 3) = 3;
end;

function TMegadriveVDP.ActiveLines: Integer;
begin
  if (FRegs[1] and 8) <> 0 then Result := 240
  else Result := 224;
end;

procedure TMegadriveVDP.UpdateDimensions;
begin
  FWidth := 256;
  if (FRegs[12] and $81) <> 0 then FWidth := 320;
  FHeight := 224;
  if (FRegs[1] and 8) <> 0 then FHeight := 240;
  if DoubleRows then FHeight := FHeight * 2;
end;

procedure TMegadriveVDP.RenderPlane(Plane, Y: Integer);
var
  X, PlaneX, PlaneY, TileX, TileY, NameAddress, Pattern: Integer;
  WidthPixels, HeightPixels, CellRows, RasterY: Integer;
  Metadata: Byte;
begin
  WidthPixels := PlaneWidthCells * 8;
  CellRows := 8;
  RasterY := Y;
  if DoubleRows then
  begin
    CellRows := 16;
    RasterY := Y div 2;
  end;
  HeightPixels := PlaneHeightCells * CellRows;
  for X := 0 to FWidth - 1 do
  begin
    if (Plane = 0) and WindowActive(X, RasterY) then Continue;
    PlaneX := (X + 1024 - HScroll(Plane, RasterY, X)) mod WidthPixels;
    PlaneY := (Y + VScroll(Plane, X)) mod HeightPixels;
    TileX := PlaneX div 8;
    TileY := PlaneY div CellRows;
    NameAddress := (PlaneAddress(Plane) + (TileY * PlaneWidthCells + TileX) * 2) and $FFFF;
    Pattern := (Word(VRAM[NameAddress]) shl 8) or VRAM[(NameAddress + 1) and $FFFF];
    if (Pattern and $8000) <> 0 then FPlanePriority[X] := True;
    Metadata := TileMetadata(Pattern, PlaneX, PlaneY);
    if Metadata = 0 then Continue;
    if (Metadata and $40) <> 0 then FPlaneHigh[X] := Metadata
    else FPlaneLow[X] := Metadata;
  end;
end;

procedure TMegadriveVDP.RenderWindow(Y: Integer);
var
  X, NameAddress, Pattern, RasterY: Integer;
  Metadata: Byte;
begin
  RasterY := Y;
  if DoubleRows then RasterY := Y div 2;
  for X := 0 to FWidth - 1 do
  begin
    if not WindowActive(X, RasterY) then Continue;
    NameAddress := (PlaneAddress(2) + ((RasterY div 8) * WindowWidthCells + (X div 8)) * 2) and $FFFF;
    Pattern := (Word(VRAM[NameAddress]) shl 8) or VRAM[(NameAddress + 1) and $FFFF];
    if (Pattern and $8000) <> 0 then FPlanePriority[X] := True;
    Metadata := TileMetadata(Pattern, X, Y);
    if Metadata = 0 then Continue;
    if (Metadata and $40) <> 0 then FPlaneHigh[X] := Metadata
    else FPlaneLow[X] := Metadata;
  end;
end;

procedure TMegadriveVDP.CollectSprites(Y: Integer);
var
  Index, Visited, Visible, MaxCount, Quota, Address, SX, SY, W, H, Next,
    TableSize, Origin, CellRows: Integer;
  SeenUnmasked: Boolean;
begin
  Origin := 128;
  CellRows := 8;
  if DoubleRows then
  begin
    Origin := 256;
    CellRows := 16;
  end;
  FSpriteCount := 0;
  Index := 0;
  Visited := 0;
  Visible := 0;
  Next := 0;
  Quota := FWidth;
  MaxCount := 16;
  TableSize := 64;
  SeenUnmasked := False;
  if FWidth = 320 then
  begin
    MaxCount := 20;
    TableSize := 80;
  end;
  while (Visited < TableSize) and (Visible < MaxCount) and (Quota > 0) do
  begin
    Address := SpriteTableAddress + Index * 8;
    SY := (VRAM[(Address + 1) and $FFFF] or ((VRAM[Address and $FFFF] and 3) shl 8)) - Origin;
    H := (VRAM[(Address + 2) and $FFFF] and 3) + 1;
    W := ((VRAM[(Address + 2) and $FFFF] shr 2) and 3) + 1;
    Next := VRAM[(Address + 3) and $FFFF];
    Inc(Visited);
    if (Y >= SY) and (Y < SY + H * CellRows) then
    begin
      { A sprite at raw X 0 hides the ones behind it on this line, once
        an earlier sprite has had a non-zero X. }
      SX := ((Word(VRAM[(Address + 6) and $FFFF]) shl 8) or
        VRAM[(Address + 7) and $FFFF]) and $1FF;
      if SX <> 0 then SeenUnmasked := True
      else if SeenUnmasked then Exit;
      FSpriteIndices[FSpriteCount] := Index;
      Inc(FSpriteCount);
      Inc(Visible);
      Dec(Quota, W * 8);
      if Quota < 0 then
      begin
        FStatus := FStatus or VDP_STATUS_OVERFLOW;
        Quota := 0;
      end;
    end;
    Next := Next and $7F;
    if (Next = 0) or (Next >= TableSize) then Break;
    Index := Next;
  end;
  if (Next <> 0) and ((Visible >= MaxCount) or (Quota <= 0)) then
    FStatus := FStatus or VDP_STATUS_OVERFLOW;
end;

procedure TMegadriveVDP.RenderSprites(Y: Integer);
var
  I, Index, Address, SY, SX, W, H, Pattern, LocalX, LocalY: Integer;
  TileX, TileY, Tile, PX, PixelX, PixelY, ColorAddress, Colour, Priority, Palette: Integer;
  Origin, CellRows: Integer;
  HFlip, VFlip: Boolean;
  Metadata: Byte;
begin
  CollectSprites(Y);
  Origin := 128;
  CellRows := 8;
  if DoubleRows then
  begin
    Origin := 256;
    CellRows := 16;
  end;
  for I := FSpriteCount - 1 downto 0 do
  begin
    Index := FSpriteIndices[I];
    Address := SpriteTableAddress + Index * 8;
    SY := (VRAM[(Address + 1) and $FFFF] or ((VRAM[Address and $FFFF] and 3) shl 8)) - Origin;
    SX := (((Word(VRAM[(Address + 6) and $FFFF]) shl 8) or
      VRAM[(Address + 7) and $FFFF]) and $1FF) - 128;
    H := (VRAM[(Address + 2) and $FFFF] and 3) + 1;
    W := ((VRAM[(Address + 2) and $FFFF] shr 2) and 3) + 1;
    Pattern := (Word(VRAM[(Address + 4) and $FFFF]) shl 8) or
      VRAM[(Address + 5) and $FFFF];
    Tile := Pattern and $7FF;
    Priority := Ord((Pattern and $8000) <> 0);
    Palette := (Pattern shr 13) and 3;
    HFlip := (Pattern and $0800) <> 0;
    VFlip := (Pattern and $1000) <> 0;
    LocalY := Y - SY;
    for LocalX := 0 to W * 8 - 1 do
    begin
      PX := SX + LocalX;
      if (PX < 0) or (PX >= FWidth) then Continue;
      TileX := LocalX div 8;
      TileY := LocalY div CellRows;
      if HFlip then TileX := W - 1 - TileX;
      if VFlip then TileY := H - 1 - TileY;
      PixelX := LocalX and 7;
      PixelY := LocalY and (CellRows - 1);
      if HFlip then PixelX := 7 - PixelX;
      if VFlip then PixelY := CellRows - 1 - PixelY;
      ColorAddress := (Tile + TileX * H + TileY) * (CellRows * 4) + PixelY * 4 + (PixelX div 2);
      Colour := VRAM[ColorAddress and $FFFF];
      if (PixelX and 1) = 0 then Colour := Colour shr 4
      else Colour := Colour and $F;
      Colour := Colour and $F;
      if Colour = 0 then Continue;
      if FSpriteOccupied[PX] then FStatus := FStatus or VDP_STATUS_COLLISION;
      FSpriteOccupied[PX] := True;
      Metadata := Colour or (Palette shl 4) or (Priority shl 6);
      { Sprites are drawn back to front. The front sprite owns the pixel
        whatever its priority; priority only ranks it against the planes. }
      if Priority <> 0 then
      begin
        FSpriteHigh[PX] := Metadata;
        FSpriteLow[PX] := 0;
      end
      else
      begin
        FSpriteLow[PX] := Metadata;
        FSpriteHigh[PX] := 0;
      end;
    end;
  end;
end;

function TMegadriveVDP.MetadataColour(Metadata: Byte): LongWord;
var
  Index: Integer;
begin
  Index := (Metadata and $F) + ((Metadata shr 4) and 3) * 16;
  Result := FPalette[Index];
end;

function TMegadriveVDP.ShadowHighlightPixel(X, Background: Integer): LongWord;
var
  Plane, Sprite: Byte;
  Level: Integer;
begin
  Plane := FPlaneHigh[X];
  if Plane = 0 then Plane := FPlaneLow[X];
  if Plane = 0 then Plane := Background;
  { 0 is shadow, 1 normal, 2 highlight. A priority tile of either plane lifts
    the shadow, even through its transparent pixels. }
  Level := Ord(FPlanePriority[X]);
  Sprite := FSpriteHigh[X];
  if (Sprite = 0) and (FPlaneHigh[X] = 0) then Sprite := FSpriteLow[X];
  if Sprite <> 0 then
    case Sprite and $3F of
      $3E: Inc(Level);        { highlight operator: brightens what is behind }
      $3F: Level := 0;        { shadow operator }
    else
      begin
        Plane := Sprite;
        if ((Sprite and $40) <> 0) or ((Sprite and $F) = $E) then Level := 1;
      end;
    end;
  Result := MetadataColour(Plane);
  case Level of
    0: Result := $FF000000 or ((Result shr 1) and $7F7F7F);
    2: Result := $FF000000 or (((Result shr 1) and $7F7F7F) + $808080);
  end;
end;

procedure TMegadriveVDP.RenderRow(OutputY, Y: Integer);
var
  X, Background: Integer;
  PlaneMeta, SpriteMeta: Byte;
begin
  FillChar(FPlaneLow, SizeOf(FPlaneLow), 0);
  FillChar(FPlaneHigh, SizeOf(FPlaneHigh), 0);
  FillChar(FSpriteLow, SizeOf(FSpriteLow), 0);
  FillChar(FSpriteHigh, SizeOf(FSpriteHigh), 0);
  FillChar(FSpriteOccupied, SizeOf(FSpriteOccupied), 0);
  FillChar(FPlanePriority, SizeOf(FPlanePriority), 0);
  if (FRegs[1] and $40) <> 0 then
  begin
    RenderPlane(1, Y);
    RenderPlane(0, Y);
    RenderWindow(Y);
    RenderSprites(Y);
  end;
  Background := FRegs[7] and $3F;
  if (FRegs[12] and 8) <> 0 then
  begin
    for X := 0 to FWidth - 1 do
      Pixels[OutputY * VDP_MAX_WIDTH + X] := ShadowHighlightPixel(X, Background);
    Exit;
  end;
  for X := 0 to FWidth - 1 do
  begin
    PlaneMeta := FPlaneHigh[X];
    SpriteMeta := FSpriteHigh[X];
    if SpriteMeta <> 0 then PlaneMeta := SpriteMeta
    else if PlaneMeta = 0 then
    begin
      SpriteMeta := FSpriteLow[X];
      if SpriteMeta <> 0 then PlaneMeta := SpriteMeta
      else PlaneMeta := FPlaneLow[X];
    end;
    if PlaneMeta = 0 then PlaneMeta := Background;
    Pixels[OutputY * VDP_MAX_WIDTH + X] := MetadataColour(PlaneMeta);
  end;
end;

procedure TMegadriveVDP.RenderLine(Y: Integer);
begin
  if (Y < 0) or (Y >= ActiveLines) then Exit;
  if DoubleRows then
  begin
    { Both interlaced fields are drawn each frame. }
    RenderRow(Y * 2, Y * 2);
    RenderRow(Y * 2 + 1, Y * 2 + 1);
  end
  else RenderRow(Y, Y);
  FRendered := True;
end;

procedure TMegadriveVDP.FinishLine;
begin
  if not FRendered then RenderLine(FLine);
  { The horizontal interrupt comes at the end of each displayed line, so its
    handler runs in the blanking before the next one. }
  if FLine < ActiveLines then
  begin
    if FHIntCounter <= 0 then
    begin
      FHIntPending := True;
      FHIntCounter := FRegs[10];
    end
    else Dec(FHIntCounter);
  end
  else FHIntCounter := FRegs[10];
  Inc(FLine);
  FLineCycle := 0;
  FRendered := False;
  if (FLine = ActiveLines) and not FVBlankSent then
  begin
    FVBlankSent := True;
    FVIntPending := True;
    FStatus := FStatus or VDP_STATUS_VBLANK or VDP_STATUS_VINT;
  end;
  if FLine >= FLines then
  begin
    FLine := 0;
    FVBlankSent := False;
    FFrameReady := True;
    FStatus := FStatus and not VDP_STATUS_VBLANK;
  end;
end;

procedure TMegadriveVDP.Advance(Cycles: Integer);
var
  Step, Next: Integer;
begin
  if Cycles <= 0 then Exit;
  FFrameReady := False;
  while Cycles > 0 do
  begin
    Next := VDP_LINE_CYCLES - FLineCycle;
    if FLineCycle < VDP_RENDER_CYCLE then Next := VDP_RENDER_CYCLE - FLineCycle;
    Step := Cycles;
    if Step > Next then Step := Next;
    Inc(FLineCycle, Step);
    Inc(MasterTime, Step);
    Dec(Cycles, Step);
    if (FLineCycle = VDP_RENDER_CYCLE) and (FLine < ActiveLines) then RenderLine(FLine);
    if FLineCycle >= VDP_LINE_CYCLES then FinishLine;
  end;
end;

function TMegadriveVDP.InterruptLevel: Integer;
begin
  if FVIntPending and ((FRegs[1] and $20) <> 0) then Result := 6
  else if FHIntPending and ((FRegs[0] and $10) <> 0) then Result := 4
  else Result := 0;
end;

procedure TMegadriveVDP.Acknowledge(Level: Integer);
begin
  if Level = 6 then
  begin
    FVIntPending := False;
    FStatus := FStatus and not VDP_STATUS_VINT;
  end
  else if Level = 4 then FHIntPending := False;
end;

procedure TMegadriveVDP.SyncState(S: TStateIO);
var
  N: Integer;
begin
  S.Section('vdp');
  S.Block(FRegs, SizeOf(FRegs));
  S.W(FStatus);
  S.L(FControlAddress);
  S.L(FControlCode);
  S.Bool(FControlPending);
  S.Bool(FDMAFillPending);
  S.W(FReadBuffer);
  S.I(FLine);
  S.I(FLineCycle);
  S.I(FHIntCounter);
  S.Bool(FVIntPending);
  S.Bool(FHIntPending);
  S.Bool(FRendered);
  S.Bool(FVBlankSent);
  S.Bool(FFrameReady);
  S.I(FWidth);
  S.I(FHeight);
  S.I(FLines);
  S.Block(FPalette, SizeOf(FPalette));
  S.Block(FPlaneLow, SizeOf(FPlaneLow));
  S.Block(FPlaneHigh, SizeOf(FPlaneHigh));
  S.Block(FSpriteLow, SizeOf(FSpriteLow));
  S.Block(FSpriteHigh, SizeOf(FSpriteHigh));
  S.Block(FSpriteOccupied, SizeOf(FSpriteOccupied));
  S.Block(FSpriteIndices, SizeOf(FSpriteIndices));
  S.I(FSpriteCount);
  S.Block(VRAM, SizeOf(VRAM));
  S.Block(CRAM, SizeOf(CRAM));
  S.Block(VSRAM, SizeOf(VSRAM));
  S.I64(MasterTime);
  S.Bool(PAL);
  N := Length(Pixels);
  N := S.Len(N);
  if not S.Saving then SetLength(Pixels, N);
  if N > 0 then S.Block(Pixels[0], N * SizeOf(LongWord));
  if not S.Saving then
    if (FWidth <= 0) or (FWidth > VDP_MAX_WIDTH) or
      (FHeight <= 0) or (FHeight > VDP_MAX_HEIGHT) or
      (Length(Pixels) <> VDP_MAX_WIDTH * VDP_MAX_HEIGHT) or
      (FSpriteCount < 0) or (FSpriteCount > 80) then
      raise EStateError.Create('Invalid VDP geometry in save state');
end;

end.
