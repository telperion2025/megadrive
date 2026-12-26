{ SN76489 PSG adapted from RetroMul's MD.Sound unit.
  Copyright (c) 2026 HemulGM. MIT licence.
  See third_party/licenses/RetroMul-MIT.txt and NOTICE. }
unit psg;

{$mode objfpc}{$H+}{$Q-}{$R-}

interface

type
  TPSGToneState = record
    CountDown: Word;
    CountDownMaster: Word;
    Attenuation: Byte;
    OutputBit: Byte;
  end;

  TPSGNoiseState = record
    CountDown: Word;
    Attenuation: Byte;
    FakeOutputBit: Byte;
    RealOutputBit: Byte;
    FrequencyMode: Byte;
    NoiseType: Byte;
    ShiftRegister: Word;
  end;

  TPSGLatchedCommand = record
    Channel: Byte;
    IsVolumeCommand: Byte;
  end;

  TPSGConfiguration = record
    ToneDisabled: array[0..2] of Byte;
    NoiseDisabled: Byte;
  end;

  TPSGState = record
    Tones: array[0..2] of TPSGToneState;
    Noise: TPSGNoiseState;
    LatchedCommand: TPSGLatchedCommand;
  end;

  TPSG = record
    Configuration: TPSGConfiguration;
    State: TPSGState;
  end;

const
  PSG_NOISE_TYPE_PERIODIC = 0;
  PSG_NOISE_TYPE_WHITE = 1;

  PSG_VOLUMES: array[0..15] of array[0..1] of SmallInt = (
    ($1FFF, -$1FFF), ($196A, -$196A), ($1430, -$1430), ($1009, -$1009),
    ($0CBD, -$0CBD), ($0A1E, -$0A1E), ($0809, -$0809), ($0662, -$0662),
    ($0512, -$0512), ($0407, -$0407), ($0333, -$0333), ($028A, -$028A),
    ($0204, -$0204), ($019A, -$019A), ($0146, -$0146), ($0000, $0000));

procedure PSGInitialise(var Psg: TPSG);
procedure PSGDoCommand(var Psg: TPSG; Command: Cardinal);
procedure PSGUpdate(var Psg: TPSG; var SampleBuffer: array of SmallInt);

implementation

procedure PSGInitialise(var Psg: TPSG);
var
  I: Integer;
begin
  FillChar(Psg, SizeOf(Psg), 0);
  for I := 0 to High(Psg.State.Tones) do
    Psg.State.Tones[I].Attenuation := $F;
  Psg.State.Noise.Attenuation := $F;
end;

procedure PSGDoCommand(var Psg: TPSG; Command: Cardinal);
var
  Latch: Byte;
  Channel: Integer;
begin
  Latch := Ord((Command and $80) <> 0);
  if Latch <> 0 then
  begin
    Psg.State.LatchedCommand.Channel := (Command shr 5) and 3;
    Psg.State.LatchedCommand.IsVolumeCommand := Ord((Command and $10) <> 0);
  end;
  Channel := Psg.State.LatchedCommand.Channel;
  if Channel < Length(Psg.State.Tones) then
  begin
    if Psg.State.LatchedCommand.IsVolumeCommand <> 0 then
      Psg.State.Tones[Channel].Attenuation := Command and $F
    else if Latch <> 0 then
      Psg.State.Tones[Channel].CountDownMaster :=
        (Psg.State.Tones[Channel].CountDownMaster and $3F0) or (Command and $F)
    else
      Psg.State.Tones[Channel].CountDownMaster :=
        (Psg.State.Tones[Channel].CountDownMaster and $F) or ((Command and $3F) shl 4);
  end
  else if Psg.State.LatchedCommand.IsVolumeCommand <> 0 then
    Psg.State.Noise.Attenuation := Command and $F
  else
  begin
    Psg.State.Noise.NoiseType := Ord((Command and 4) <> 0);
    Psg.State.Noise.FrequencyMode := Command and 3;
    Psg.State.Noise.ShiftRegister := 1;
  end;
end;

procedure PSGUpdate(var Psg: TPSG; var SampleBuffer: array of SmallInt);
var
  ChannelIndex, SampleIndex: Integer;
  Tone: ^TPSGToneState;
begin
  for ChannelIndex := 0 to High(Psg.State.Tones) do
  begin
    if Psg.Configuration.ToneDisabled[ChannelIndex] <> 0 then Continue;
    Tone := @Psg.State.Tones[ChannelIndex];
    for SampleIndex := 0 to High(SampleBuffer) do
    begin
      if Tone^.CountDown <> 0 then Dec(Tone^.CountDown);
      if (Tone^.CountDownMaster <> 0) and (Tone^.CountDown = 0) then
      begin
        Tone^.CountDown := Tone^.CountDownMaster;
        Tone^.OutputBit := Ord(Tone^.OutputBit = 0);
      end;
      SampleBuffer[SampleIndex] := SampleBuffer[SampleIndex] +
        PSG_VOLUMES[Tone^.Attenuation][Tone^.OutputBit];
    end;
  end;

  if Psg.Configuration.NoiseDisabled <> 0 then Exit;
  for SampleIndex := 0 to High(SampleBuffer) do
  begin
    if Psg.State.Noise.CountDown <> 0 then Dec(Psg.State.Noise.CountDown);
    if Psg.State.Noise.CountDown = 0 then
    begin
      if Psg.State.Noise.FrequencyMode = 3 then
        Psg.State.Noise.CountDown := Psg.State.Tones[2].CountDownMaster
      else
        Psg.State.Noise.CountDown := $10 shl Psg.State.Noise.FrequencyMode;
      Psg.State.Noise.FakeOutputBit := Ord(Psg.State.Noise.FakeOutputBit = 0);
      if Psg.State.Noise.FakeOutputBit <> 0 then
      begin
        Psg.State.Noise.RealOutputBit := (Psg.State.Noise.ShiftRegister and $8000) shr 15;
        Psg.State.Noise.ShiftRegister := (Psg.State.Noise.ShiftRegister shl 1) or
          Psg.State.Noise.RealOutputBit;
        if Psg.State.Noise.NoiseType = PSG_NOISE_TYPE_WHITE then
          Psg.State.Noise.ShiftRegister := Psg.State.Noise.ShiftRegister xor
            ((Psg.State.Noise.ShiftRegister and $2000) shr 13);
      end;
    end;
    SampleBuffer[SampleIndex] := SampleBuffer[SampleIndex] +
      PSG_VOLUMES[Psg.State.Noise.Attenuation][Psg.State.Noise.RealOutputBit];
  end;
end;

end.
