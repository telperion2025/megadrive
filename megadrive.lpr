program megadrive;

{$mode objfpc}{$H+}

uses
  SysUtils, cartridge, machine, audio, mdfrontend;

const
  VERSION = '0.1.0';

type
  TOptions = record
    Headless, ForceWindow: Boolean;
    Frames: QWord;
    FramesSet: Boolean;
    PPMFile, WAVFile, SRAMFile, StateFile: string;
    LoadStateFile, SaveStateFile, Region: string;
    Scale: Integer;
    NoAudio, UseSRAM: Boolean;
    ShowHelp, ShowVersion: Boolean;
    ROMFile: string;
  end;

procedure Usage;
begin
  WriteLn('Usage: megadrive [options] <rom.bin|rom.smd>');
  WriteLn('  --headless              run without SDL2 (default: 60 frames)');
  WriteLn('  --window                run in an SDL2 window (default)');
  WriteLn('  --frames N              stop after N frames; 0 means until quit');
  WriteLn('  --ppm FILE              write the final frame as a binary PPM');
  WriteLn('  --wav FILE              record all emulated audio as 44.1 kHz stereo WAV');
  WriteLn('  --sram FILE             battery-backed RAM file (default: ROM name .sav)');
  WriteLn('  --no-sram               do not load or save battery-backed RAM');
  WriteLn('  --state FILE            F5/F6 save-state file (default: ROM name .mdstate)');
  WriteLn('  --load-state FILE       load a save state before emulation');
  WriteLn('  --save-state FILE       save a state after emulation');
  WriteLn('  --region REGION         auto, japan, usa, europe, ntsc, or pal');
  WriteLn('  --scale N               initial window scale, 1 to 4 (default: 2)');
  WriteLn('  --no-audio              disable SDL audio output');
  WriteLn('  --help                  show this help');
  WriteLn('  --version               show the version');
  WriteLn;
  WriteLn('Window keys: arrows move; Z/X/C are A/B/C; Enter is Start;');
  WriteLn('A/S/D and Space are X/Y/Z/Mode. Player 2 uses IJKL, N/M/comma,');
  WriteLn('period, Q/W/E and Tab. F5 saves, F6 loads, F8 resets, F11 toggles');
  WriteLn('fullscreen, and Escape quits.');
end;

function OptionValue(var Index: Integer): string;
begin
  Inc(Index);
  if Index > ParamCount then raise Exception.Create('Missing value for ' + ParamStr(Index - 1));
  Result := ParamStr(Index);
end;

procedure ParseOptions(out O: TOptions);
var
  I: Integer;
  Arg, Value: string;
  Parsed: Int64;
begin
  FillChar(O, SizeOf(O), 0);
  O.Scale := 2;
  O.UseSRAM := True;
  O.Region := 'auto';
  I := 1;
  while I <= ParamCount do
  begin
    Arg := ParamStr(I);
    if Arg = '--help' then
    begin
      O.ShowHelp := True;
      Exit;
    end;
    if Arg = '--version' then
    begin
      O.ShowVersion := True;
      Exit;
    end;
    if Arg = '--headless' then O.Headless := True
    else if Arg = '--window' then O.ForceWindow := True
    else if Arg = '--no-audio' then O.NoAudio := True
    else if Arg = '--no-sram' then O.UseSRAM := False
    else if Arg = '--frames' then
    begin
      Value := OptionValue(I);
      Parsed := StrToInt64(Value);
      if Parsed < 0 then raise Exception.Create('--frames must not be negative');
      O.Frames := Parsed;
      O.FramesSet := True;
    end
    else if Arg = '--ppm' then O.PPMFile := OptionValue(I)
    else if Arg = '--wav' then O.WAVFile := OptionValue(I)
    else if Arg = '--sram' then
    begin
      O.SRAMFile := OptionValue(I);
      O.UseSRAM := True;
    end
    else if Arg = '--state' then O.StateFile := OptionValue(I)
    else if Arg = '--load-state' then O.LoadStateFile := OptionValue(I)
    else if Arg = '--save-state' then O.SaveStateFile := OptionValue(I)
    else if Arg = '--region' then O.Region := LowerCase(OptionValue(I))
    else if Arg = '--scale' then
    begin
      O.Scale := StrToInt(OptionValue(I));
      if (O.Scale < 1) or (O.Scale > 4) then
        raise Exception.Create('--scale must be between 1 and 4');
    end
    else if (Length(Arg) > 0) and (Arg[1] = '-') then
      raise Exception.Create('Unknown option: ' + Arg)
    else if O.ROMFile = '' then O.ROMFile := Arg
    else
      raise Exception.Create('More than one ROM file was supplied');
    Inc(I);
  end;
  if O.Headless and O.ForceWindow then
    raise Exception.Create('--headless and --window are mutually exclusive');
  if O.ROMFile = '' then raise Exception.Create('No ROM file was supplied');
  if O.Headless and not O.FramesSet then
  begin
    O.Frames := 60;
    O.FramesSet := True;
  end;
  if O.Headless and (O.Frames = 0) then
    raise Exception.Create('Headless mode requires --frames with a value greater than zero');
  if (O.Region <> 'auto') and (O.Region <> 'japan') and (O.Region <> 'usa') and
    (O.Region <> 'europe') and (O.Region <> 'ntsc') and (O.Region <> 'pal') then
    raise Exception.Create('Unknown region: ' + O.Region);
  if O.SRAMFile = '' then O.SRAMFile := ChangeFileExt(O.ROMFile, '.sav');
  if O.StateFile = '' then O.StateFile := ChangeFileExt(O.ROMFile, '.mdstate');
end;

procedure Run(const O: TOptions);
var
  ROM: TMDCartridge;
  Machine: TMegadriveMachine;
  Frontend: TMDFrontend;
  Recorder: TMegadriveWAVRecorder;
  Action: TMDFrontendAction;
  Frame: QWord;
  Quit: Boolean;
begin
  ROM := TMDCartridge.Create(O.ROMFile);
  if O.Region = 'japan' then ROM.Region := Japan
  else if O.Region = 'europe' then ROM.Region := Europe
  else if (O.Region = 'usa') or (O.Region = 'ntsc') then ROM.Region := USA
  else if O.Region = 'pal' then ROM.Region := Europe;
  Machine := TMegadriveMachine.Create(ROM);
  try
    if O.UseSRAM then Machine.LoadBattery(O.SRAMFile);
    if O.LoadStateFile <> '' then Machine.LoadState(O.LoadStateFile);
    Frontend := nil;
    Recorder := nil;
    try
      if O.WAVFile <> '' then Recorder := TMegadriveWAVRecorder.Create(O.WAVFile);
      if not O.Headless then Frontend := TMDFrontend.Create(Machine, O.Scale, O.NoAudio);
      Frame := 0;
      Quit := False;
      while not Quit and ((O.Frames = 0) or (Frame < O.Frames)) do
      begin
        if O.Headless then Machine.RunFrame
        else
        begin
          Frontend.PollEvents(Action);
          case Action of
            faQuit: Quit := True;
            faSaveState:
            try
              Machine.SaveState(O.StateFile);
              WriteLn('Saved state to ', O.StateFile);
            except
              on E: Exception do WriteLn(StdErr, 'cannot save state: ', E.Message);
            end;
            faLoadState:
            try
              Machine.LoadState(O.StateFile);
              WriteLn('Loaded state from ', O.StateFile);
            except
              on E: Exception do WriteLn(StdErr, 'cannot load state: ', E.Message);
            end;
            faReset: Machine.Reset;
          end;
          if Quit then Break;
          Frontend.RunFrame;
        end;
        if Recorder <> nil then Recorder.Append(Machine.Audio);
        Inc(Frame);
      end;
    finally
      Frontend.Free;
      Recorder.Free;
      { Also reached when the frontend fails, so progress is not lost. }
      if O.UseSRAM then Machine.SaveBattery(O.SRAMFile);
    end;
    if O.PPMFile <> '' then Machine.SavePPM(O.PPMFile);
    if O.SaveStateFile <> '' then Machine.SaveState(O.SaveStateFile);
    WriteLn(Format('frames=%u pc=%s video=%dx%d fps=%.2f',
      [Frame, HexStr(Machine.CPU.PC, 8), Machine.VDP.Width, Machine.VDP.Height,
      Machine.FramesPerSecond]));
  finally
    Machine.Free;
  end;
end;

var
  Options: TOptions;

begin
  if ParamCount = 0 then
  begin
    Usage;
    Halt(2);
  end;
  try
    ParseOptions(Options);
    if Options.ShowHelp then Usage
    else if Options.ShowVersion then WriteLn('megadrive ', VERSION)
    else Run(Options);
  except
    on E: Exception do
    begin
      WriteLn(StdErr, 'megadrive: ', E.Message);
      Halt(1);
    end;
  end;
end.
