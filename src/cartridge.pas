{ Mega Drive cartridge loading adapted from RetroMul.
  Copyright (c) 2026 HemulGM. MIT licence.
  See third_party/licenses/RetroMul-MIT.txt and NOTICE. }
unit cartridge;

{$mode objfpc}{$H+}{$Q-}{$R-}

interface

uses
  Classes, SysUtils, savestate;

const
  MD_ROM_COPIER_HEADER_SIZE = 512;
  SMD_BLOCK_SIZE = $4000;
  SMD_HALF_BLOCK_SIZE = SMD_BLOCK_SIZE div 2;
  MD_ROM_HEADER_OFFSET = $100;
  MD_ROM_ALTERNATE_HEADER_OFFSET = $200;

type
  TMDRegion = (Japan, USA, Europe);

  EMDCartridge = class(Exception);

  TMDCartridge = class
  private
    FData: TBytes;
    FTitle: string;
    FRegion: TMDRegion;
    FHeaderOffset: Integer;
    FValidHeader: Boolean;
    FSRAM: TBytes;
    FSRAMStart, FSRAMEnd, FSRAMStride: Cardinal;
    FSRAMDirty, FSRAMEnabled, FSRAMReadOnly: Boolean;
    function HeaderText(Offset, Count: Integer): string;
    procedure DetectRegion;
    procedure DetectSRAM;
    procedure Normalize(const Source: TBytes; const Extension: string);
  public
    constructor Create(const FileName: string); overload;
    constructor Create(const Data: TBytes; const Extension: string = ''); overload;
    function ReadByte(Address: Cardinal): Byte;
    function ReadWord(Address: Cardinal): Word;
    function SRAMIndex(Address: Cardinal; out Index: Cardinal): Boolean;
    function ReadSRAM(Address: Cardinal): Byte;
    procedure WriteSRAM(Address: Cardinal; Value: Byte);
    { $A130F1: bit 0 maps SRAM over the ROM, bit 1 write-protects it. }
    procedure ResetSRAMControl;
    procedure WriteSRAMControl(Value: Byte);
    procedure LoadBattery(const Data: TBytes);
    function BatteryData: TBytes;
    procedure SaveBattery(const FileName: string);
    procedure SyncState(S: TStateIO);
    property Data: TBytes read FData;
    property Title: string read FTitle;
    property Region: TMDRegion read FRegion write FRegion;
    property ValidHeader: Boolean read FValidHeader;
    property SRAMStart: Cardinal read FSRAMStart;
    property SRAMEnd: Cardinal read FSRAMEnd;
    property SRAMDirty: Boolean read FSRAMDirty write FSRAMDirty;
  end;

function ReadFileBytes(const FileName: string): TBytes;

implementation

function ReadFileBytes(const FileName: string): TBytes;
var
  Stream: TFileStream;
begin
  Result := nil;
  Stream := TFileStream.Create(FileName, fmOpenRead or fmShareDenyNone);
  try
    if Stream.Size > 64 * 1024 * 1024 + MD_ROM_COPIER_HEADER_SIZE then
      raise EMDCartridge.Create('Mega Drive ROM is too large');
    SetLength(Result, Stream.Size);
    if Length(Result) > 0 then Stream.ReadBuffer(Result[0], Length(Result));
  finally
    Stream.Free;
  end;
end;

constructor TMDCartridge.Create(const FileName: string);
begin
  Create(ReadFileBytes(FileName), LowerCase(ExtractFileExt(FileName)));
end;

constructor TMDCartridge.Create(const Data: TBytes; const Extension: string);
begin
  inherited Create;
  FRegion := USA;
  FHeaderOffset := MD_ROM_HEADER_OFFSET;
  Normalize(Data, LowerCase(Extension));
  { Some dumps end on an odd byte; the bus is 16 bits wide. }
  if Odd(Length(FData)) then
  begin
    SetLength(FData, Length(FData) + 1);
    FData[High(FData)] := $FF;
  end;
  if Length(FData) < MD_ROM_HEADER_OFFSET + 4 then
    raise EMDCartridge.Create('Invalid Mega Drive ROM size');
  FValidHeader := HeaderText(FHeaderOffset, 4) = 'SEGA';
  if not FValidHeader and (Length(FData) >= MD_ROM_ALTERNATE_HEADER_OFFSET + 4) and
    (HeaderText(MD_ROM_ALTERNATE_HEADER_OFFSET, 4) = 'SEGA') then
  begin
    FHeaderOffset := MD_ROM_ALTERNATE_HEADER_OFFSET;
    FValidHeader := True;
  end;
  if FValidHeader then
  begin
    FTitle := HeaderText(FHeaderOffset + $50, 48);
    if FTitle = '' then FTitle := HeaderText(FHeaderOffset + $20, 48);
    DetectRegion;
    DetectSRAM;
  end;
  ResetSRAMControl;
end;

procedure TMDCartridge.Normalize(const Source: TBytes; const Extension: string);
var
  Block, I, SourceOffset: Integer;
  HasHeader: Boolean;
begin
  HasHeader := (Length(Source) >= MD_ROM_HEADER_OFFSET + 4) and
    ((Source[MD_ROM_HEADER_OFFSET] = Ord('S')) and
     (Source[MD_ROM_HEADER_OFFSET + 1] = Ord('E')) and
     (Source[MD_ROM_HEADER_OFFSET + 2] = Ord('G')) and
     (Source[MD_ROM_HEADER_OFFSET + 3] = Ord('A')));
  if (Extension = '.smd') and not HasHeader then
  begin
    if (Length(Source) <= MD_ROM_COPIER_HEADER_SIZE) or
      ((Length(Source) - MD_ROM_COPIER_HEADER_SIZE) mod SMD_BLOCK_SIZE <> 0) then
      raise EMDCartridge.Create('Invalid SMD size');
    SetLength(FData, Length(Source) - MD_ROM_COPIER_HEADER_SIZE);
    for Block := 0 to Length(FData) div SMD_BLOCK_SIZE - 1 do
    begin
      SourceOffset := MD_ROM_COPIER_HEADER_SIZE + Block * SMD_BLOCK_SIZE;
      for I := 0 to SMD_HALF_BLOCK_SIZE - 1 do
      begin
        FData[Block * SMD_BLOCK_SIZE + I * 2] := Source[SourceOffset + SMD_HALF_BLOCK_SIZE + I];
        FData[Block * SMD_BLOCK_SIZE + I * 2 + 1] := Source[SourceOffset + I];
      end;
    end;
  end
  else
  begin
    FData := Copy(Source);
    if (Length(FData) >= MD_ROM_HEADER_OFFSET + 4) and
      (FData[MD_ROM_HEADER_OFFSET] = Ord('E')) and
      (FData[MD_ROM_HEADER_OFFSET + 1] = Ord('S')) and
      (FData[MD_ROM_HEADER_OFFSET + 2] = Ord('G')) and
      (FData[MD_ROM_HEADER_OFFSET + 3] = Ord('A')) then
      for I := 0 to Length(FData) div 2 - 1 do
      begin
        SourceOffset := FData[I * 2];
        FData[I * 2] := FData[I * 2 + 1];
        FData[I * 2 + 1] := SourceOffset;
      end;
  end;
end;

function TMDCartridge.HeaderText(Offset, Count: Integer): string;
var
  I: Integer;
begin
  Result := '';
  if Offset < 0 then Exit;
  for I := Offset to Offset + Count - 1 do
    if (I >= 0) and (I < Length(FData)) and (FData[I] >= 32) and (FData[I] < 127) then
      Result := Result + Char(FData[I]);
  Result := Trim(Result);
end;

procedure TMDCartridge.DetectRegion;
var
  Text: string;
  Mask: Integer;
begin
  { Prefer NTSC for multi-region cartridges. Older headers list J, U and E;
    newer ones hold one hexadecimal mask digit (Japan 1, USA 4, Europe 8). }
  Text := UpperCase(HeaderText(FHeaderOffset + $F0, 16));
  FRegion := USA;
  if Pos('U', Text) > 0 then Exit;
  if Pos('J', Text) > 0 then FRegion := Japan
  else if Pos('E', Text) > 0 then FRegion := Europe
  else if (Length(Text) = 1) and TryStrToInt('$' + Text, Mask) and (Mask and 4 = 0) then
  begin
    if Mask and 1 <> 0 then FRegion := Japan
    else if Mask and 8 <> 0 then FRegion := Europe;
  end;
end;

procedure TMDCartridge.DetectSRAM;
var
  StartAddress, EndAddress: Cardinal;
begin
  if ReadWord($1B0) <> $5241 then Exit;
  StartAddress := (Cardinal(ReadWord($1B4)) shl 16) or ReadWord($1B6);
  EndAddress := (Cardinal(ReadWord($1B8)) shl 16) or ReadWord($1BA);
  if (StartAddress > EndAddress) or (EndAddress >= $400000) or
    (EndAddress - StartAddress >= $20000) then Exit;
  FSRAMStart := StartAddress;
  FSRAMEnd := EndAddress;
  if (StartAddress and 1) = (EndAddress and 1) then FSRAMStride := 2
  else FSRAMStride := 1;
  SetLength(FSRAM, (EndAddress - StartAddress) div FSRAMStride + 1);
end;

function TMDCartridge.ReadByte(Address: Cardinal): Byte;
begin
  if Length(FData) = 0 then Result := $FF
  else Result := FData[Address mod Cardinal(Length(FData))];
end;

function TMDCartridge.ReadWord(Address: Cardinal): Word;
begin
  Address := Address and $FFFFFE;
  Result := (Word(ReadByte(Address)) shl 8) or ReadByte(Address + 1);
end;

function TMDCartridge.SRAMIndex(Address: Cardinal; out Index: Cardinal): Boolean;
begin
  Result := FSRAMEnabled and (Length(FSRAM) <> 0) and (Address >= FSRAMStart) and (Address <= FSRAMEnd) and
    (((Address - FSRAMStart) mod FSRAMStride) = 0);
  if Result then Index := (Address - FSRAMStart) div FSRAMStride
  else Index := 0;
end;

function TMDCartridge.ReadSRAM(Address: Cardinal): Byte;
var
  Index: Cardinal;
begin
  if SRAMIndex(Address, Index) then Result := FSRAM[Index]
  else Result := $FF;
end;

procedure TMDCartridge.WriteSRAM(Address: Cardinal; Value: Byte);
var
  Index: Cardinal;
begin
  if not FSRAMReadOnly and SRAMIndex(Address, Index) and (FSRAM[Index] <> Value) then
  begin
    FSRAM[Index] := Value;
    FSRAMDirty := True;
  end;
end;

procedure TMDCartridge.ResetSRAMControl;
begin
  { Without a ROM under it, SRAM is always visible. }
  FSRAMEnabled := (Length(FSRAM) <> 0) and (Cardinal(Length(FData)) <= FSRAMStart);
  FSRAMReadOnly := False;
end;

procedure TMDCartridge.WriteSRAMControl(Value: Byte);
begin
  FSRAMEnabled := (Value and 1) <> 0;
  FSRAMReadOnly := (Value and 2) <> 0;
end;

procedure TMDCartridge.LoadBattery(const Data: TBytes);
begin
  if Length(Data) <> Length(FSRAM) then
    raise EMDCartridge.Create('Invalid Mega Drive SRAM file size');
  FSRAM := Copy(Data);
  FSRAMDirty := False;
end;

function TMDCartridge.BatteryData: TBytes;
begin
  Result := Copy(FSRAM);
end;

procedure TMDCartridge.SaveBattery(const FileName: string);
var
  Stream: TFileStream;
begin
  if Length(FSRAM) = 0 then Exit;
  Stream := TFileStream.Create(FileName, fmCreate);
  try
    Stream.WriteBuffer(FSRAM[0], Length(FSRAM));
    FSRAMDirty := False;
  finally
    Stream.Free;
  end;
end;

procedure TMDCartridge.SyncState(S: TStateIO);
var
  RegionValue: Byte;
begin
  S.Section('cartridge');
  RegionValue := Ord(FRegion);
  S.B(RegionValue);
  if not S.Saving then
  begin
    if RegionValue > Ord(High(TMDRegion)) then
      raise EStateError.Create('Invalid region in save state');
    FRegion := TMDRegion(RegionValue);
  end;
  S.L(FSRAMStart);
  S.L(FSRAMEnd);
  S.L(FSRAMStride);
  S.Bool(FSRAMDirty);
  S.Bool(FSRAMEnabled);
  S.Bool(FSRAMReadOnly);
  S.Bytes(FSRAM);
  if not S.Saving then
    if (Length(FSRAM) <> 0) and
      (((FSRAMStride <> 1) and (FSRAMStride <> 2)) or (FSRAMStart > FSRAMEnd)) then
      raise EStateError.Create('Invalid SRAM geometry in save state');
end;

end.
