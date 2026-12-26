{ Mega Drive YM2612/SN76489 mixer and PCM output.
  FM and PSG algorithms are reused from RetroMul/RetroTuneFPC under MIT terms. }
unit audio;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, psg, HW.Sound.YM2612, savestate;

const
  MD_SAMPLE_RATE = 44100;

type
  TMegadriveWAVRecorder = class;

  TMegadriveAudio = class
  private
    FAudioTime, FNextFM, FNextPSG, FNextPCM, FLastPCM: Int64;
    FPCMNumber: Integer;
    FMasterClock: Integer;
    FFMLeft, FFMRight, FPSG: Double;
    FAreaLeft, FAreaRight: Double;
    procedure AppendSample(Left, Right: SmallInt);
  public
    FM: TFM;
    PSG: TPSG;
    Samples: array of SmallInt;
    SampleFrames: Integer;
    constructor Create;
    procedure Reset(MasterClock: Integer);
    procedure ResetFM;
    procedure ClearSamples;
    procedure Advance(Target: Int64);
    procedure WriteYM(Address: Cardinal; Value: Byte);
    procedure WritePSG(Value: Byte);
    function YMStatus: Byte;
    procedure SaveWAV(const FileName: string);
    procedure SyncState(S: TStateIO);
    property MasterClock: Integer read FMasterClock;
  end;

  TMegadriveWAVRecorder = class
  private
    FStream: TFileStream;
    FDataSize: LongWord;
    procedure WriteHeader;
  public
    constructor Create(const FileName: string);
    destructor Destroy; override;
    procedure Append(Audio: TMegadriveAudio);
  end;

implementation

constructor TMegadriveAudio.Create;
begin
  inherited Create;
  SetLength(Samples, 8192 * 2);
  Reset(53693175);
end;

procedure TMegadriveAudio.Reset(MasterClock: Integer);
begin
  FMasterClock := MasterClock;
  FillChar(FM, SizeOf(FM), 0);
  FillChar(PSG, SizeOf(PSG), 0);
  FMInitialise(FM);
  PSGInitialise(PSG);
  FAudioTime := 0;
  FNextFM := 1008;
  FNextPSG := 240;
  FPCMNumber := 1;
  FNextPCM := FMasterClock div MD_SAMPLE_RATE;
  FLastPCM := 0;
  FFMLeft := 0;
  FFMRight := 0;
  FPSG := 0;
  FAreaLeft := 0;
  FAreaRight := 0;
  SampleFrames := 0;
end;

procedure TMegadriveAudio.ResetFM;
begin
  FMInitialise(FM);
end;

procedure TMegadriveAudio.ClearSamples;
begin
  SampleFrames := 0;
  FAreaLeft := 0;
  FAreaRight := 0;
  FLastPCM := FAudioTime;
  FPCMNumber := (FAudioTime * MD_SAMPLE_RATE) div FMasterClock + 1;
  FNextPCM := Int64(FPCMNumber) * FMasterClock div MD_SAMPLE_RATE;
end;

procedure TMegadriveAudio.AppendSample(Left, Right: SmallInt);
begin
  if SampleFrames >= Length(Samples) div 2 then Exit;
  Samples[SampleFrames * 2] := Left;
  Samples[SampleFrames * 2 + 1] := Right;
  Inc(SampleFrames);
end;

procedure TMegadriveAudio.Advance(Target: Int64);
var
  Next, Delta, Span: Int64;
  FMSamples: array[0..1] of SmallInt;
  PSGSamples: array[0..0] of SmallInt;
  Left, Right: Integer;
begin
  while FAudioTime < Target do
  begin
    Next := Target;
    if FNextFM < Next then Next := FNextFM;
    if FNextPSG < Next then Next := FNextPSG;
    if FNextPCM < Next then Next := FNextPCM;
    Delta := Next - FAudioTime;
    FAreaLeft := FAreaLeft + (FFMLeft + FPSG) * Delta;
    FAreaRight := FAreaRight + (FFMRight + FPSG) * Delta;
    if Next div 7 > FAudioTime div 7 then
      FMAdvanceBusy(FM, Next div 7 - FAudioTime div 7);
    FAudioTime := Next;
    if Next = FNextFM then
    begin
      FMSamples[0] := 0;
      FMSamples[1] := 0;
      FMOutputSamples(FM, FMSamples);
      FFMLeft := FMSamples[0];
      FFMRight := FMSamples[1];
      Inc(FNextFM, 1008);
    end;
    if Next = FNextPSG then
    begin
      PSGSamples[0] := 0;
      PSGUpdate(PSG, PSGSamples);
      FPSG := PSGSamples[0] / 8.0;
      Inc(FNextPSG, 240);
    end;
    if Next = FNextPCM then
    begin
      Span := Next - FLastPCM;
      if Span <= 0 then Span := 1;
      Left := EnsureRange(Round(FAreaLeft / Span), -32768, 32767);
      Right := EnsureRange(Round(FAreaRight / Span), -32768, 32767);
      AppendSample(Left, Right);
      FAreaLeft := 0;
      FAreaRight := 0;
      FLastPCM := Next;
      Inc(FPCMNumber);
      FNextPCM := Int64(FPCMNumber) * FMasterClock div MD_SAMPLE_RATE;
    end;
  end;
end;

procedure TMegadriveAudio.WriteYM(Address: Cardinal; Value: Byte);
begin
  case Address and 3 of
    0: FMDoAddress(FM, 0, Value);
    1: FMDoData(FM, Value);
    2: FMDoAddress(FM, 1, Value);
    3: FMDoData(FM, Value);
  end;
end;

procedure TMegadriveAudio.WritePSG(Value: Byte);
begin
  PSGDoCommand(PSG, Value);
end;

function TMegadriveAudio.YMStatus: Byte;
begin
  Result := FM.State.Status;
end;

constructor TMegadriveWAVRecorder.Create(const FileName: string);
begin
  inherited Create;
  FStream := TFileStream.Create(FileName, fmCreate);
  FDataSize := 0;
  WriteHeader;
end;

procedure TMegadriveWAVRecorder.WriteHeader;

  procedure PutString(const S: AnsiString);
  begin
    FStream.WriteBuffer(S[1], Length(S));
  end;

  procedure Put32(Value: LongWord);
  begin
    Value := NtoLE(Value);
    FStream.WriteBuffer(Value, 4);
  end;

  procedure Put16(Value: Word);
  begin
    Value := NtoLE(Value);
    FStream.WriteBuffer(Value, 2);
  end;

begin
  FStream.Seek(0, soBeginning);
  PutString('RIFF');
  Put32(36 + FDataSize);
  PutString('WAVE');
  PutString('fmt ');
  Put32(16);
  Put16(1);
  Put16(2);
  Put32(MD_SAMPLE_RATE);
  Put32(MD_SAMPLE_RATE * 4);
  Put16(4);
  Put16(16);
  PutString('data');
  Put32(FDataSize);
end;

destructor TMegadriveWAVRecorder.Destroy;
begin
  if FStream <> nil then
  begin
    WriteHeader;
    FStream.Free;
    FStream := nil;
  end;
  inherited Destroy;
end;

procedure TMegadriveWAVRecorder.Append(Audio: TMegadriveAudio);
var
  Bytes: LongWord;
  NewSize: QWord;
begin
  if Audio.SampleFrames = 0 then Exit;
  Bytes := Audio.SampleFrames * 4;
  NewSize := QWord(FDataSize) + Bytes;
  if NewSize > High(LongWord) - 36 then
    raise EWriteError.Create('WAV capture exceeds the 4 GiB format limit');
  FStream.Seek(0, soEnd);
  FStream.WriteBuffer(Audio.Samples[0], Bytes);
  FDataSize := NewSize;
end;

procedure TMegadriveAudio.SyncState(S: TStateIO);
var
  N: Integer;
begin
  S.Section('audio');
  S.I64(FAudioTime);
  S.I64(FNextFM);
  S.I64(FNextPSG);
  S.I64(FNextPCM);
  S.I64(FLastPCM);
  S.I(FPCMNumber);
  S.I(FMasterClock);
  S.D(FFMLeft);
  S.D(FFMRight);
  S.D(FPSG);
  S.D(FAreaLeft);
  S.D(FAreaRight);
  S.Block(FM, SizeOf(FM));
  S.Block(PSG, SizeOf(PSG));
  S.I(SampleFrames);
  N := Length(Samples);
  N := S.Len(N);
  if not S.Saving then SetLength(Samples, N);
  if N > 0 then S.Block(Samples[0], N * SizeOf(SmallInt));
  if not S.Saving then
    if (SampleFrames < 0) or (SampleFrames > Length(Samples) div 2) or
      (FMasterClock <= 0) then
      raise EStateError.Create('Invalid audio state');
end;

procedure TMegadriveAudio.SaveWAV(const FileName: string);
var
  Stream: TFileStream;
  DataSize: LongWord;

  procedure PutString(const S: AnsiString);
  begin
    Stream.WriteBuffer(S[1], Length(S));
  end;

  procedure Put32(Value: LongWord);
  begin
    Value := NtoLE(Value);
    Stream.WriteBuffer(Value, 4);
  end;

  procedure Put16(Value: Word);
  begin
    Value := NtoLE(Value);
    Stream.WriteBuffer(Value, 2);
  end;

begin
  DataSize := SampleFrames * 4;
  Stream := TFileStream.Create(FileName, fmCreate);
  try
    PutString('RIFF');
    Put32(36 + DataSize);
    PutString('WAVE');
    PutString('fmt ');
    Put32(16);
    Put16(1);
    Put16(2);
    Put32(MD_SAMPLE_RATE);
    Put32(MD_SAMPLE_RATE * 4);
    Put16(4);
    Put16(16);
    PutString('data');
    Put32(DataSize);
    if DataSize > 0 then Stream.WriteBuffer(Samples[0], DataSize);
  finally
    Stream.Free;
  end;
end;

end.
