unit mdfrontend;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Math, machine, vdp, input, audio, sdl2lib;

type
  TMDFrontendAction = (faNone, faQuit, faSaveState, faLoadState, faReset);

  TMDFrontend = class
  private
    FMachine: TMegadriveMachine;
    FWindow: PSDL_Window;
    FRenderer: PSDL_Renderer;
    FTexture: PSDL_Texture;
    FAudioDevice: TSDL_AudioDeviceID;
    FInitialized, FNoAudio, FFullscreen: Boolean;
    FScale, FTextureWidth, FTextureHeight: Integer;
    FButtons: array[1..2] of TMDButtons;
    FNextFrame: Double;
    procedure Release;
    procedure ApplyInput;
    procedure HandleKey(Scancode: LongInt; IsDown: Boolean; var Action: TMDFrontendAction);
    procedure EnsureTexture;
    procedure QueueAudio;
  public
    constructor Create(AMachine: TMegadriveMachine; Scale: Integer; NoAudio: Boolean);
    destructor Destroy; override;
    procedure PollEvents(out Action: TMDFrontendAction);
    procedure RunFrame;
    property AudioDevice: TSDL_AudioDeviceID read FAudioDevice;
  end;

implementation

constructor TMDFrontend.Create(AMachine: TMegadriveMachine; Scale: Integer; NoAudio: Boolean);
var
  Error: string;
  InitFlags: LongWord;
  Desired, Obtained: TSDL_AudioSpec;
begin
  inherited Create;
  FMachine := AMachine;
  FScale := Scale;
  FNoAudio := NoAudio;
  FButtons[1] := [];
  FButtons[2] := [];
  try
    { Graphics drivers are C code and expect floating-point traps to be off;
      Free Pascal turns them on, which crashes window creation. }
    SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow,
      exUnderflow, exPrecision]);
    if not LoadSDL2(Error) then raise Exception.Create(Error);
    InitFlags := SDL_INIT_VIDEO or SDL_INIT_EVENTS or SDL_INIT_TIMER;
    if not FNoAudio then InitFlags := InitFlags or SDL_INIT_AUDIO;
    if SDL_Init(InitFlags) <> 0 then
      raise Exception.Create('SDL_Init: ' + SDLError);
    FInitialized := True;
    SDL_SetHint('SDL_RENDER_SCALE_QUALITY', 'nearest');
    FWindow := SDL_CreateWindow('Mega Drive - Pascal', SDL_WINDOWPOS_CENTERED,
      SDL_WINDOWPOS_CENTERED, VDP_MAX_WIDTH * FScale, FMachine.VDP.ActiveLines * FScale,
      SDL_WINDOW_SHOWN or SDL_WINDOW_RESIZABLE or SDL_WINDOW_ALLOW_HIGHDPI);
    if FWindow = nil then raise Exception.Create('SDL_CreateWindow: ' + SDLError);
    FRenderer := SDL_CreateRenderer(FWindow, -1, SDL_RENDERER_ACCELERATED or SDL_RENDERER_PRESENTVSYNC);
    if FRenderer = nil then FRenderer := SDL_CreateRenderer(FWindow, -1, 0);
    if FRenderer = nil then raise Exception.Create('SDL_CreateRenderer: ' + SDLError);
    FTextureWidth := FMachine.VDP.Width;
    FTextureHeight := FMachine.VDP.Height;
    FTexture := SDL_CreateTexture(FRenderer, SDL_PIXELFORMAT_ARGB8888,
      SDL_TEXTUREACCESS_STREAMING, FTextureWidth, FTextureHeight);
    if FTexture = nil then raise Exception.Create('SDL_CreateTexture: ' + SDLError);
    if not FNoAudio and Assigned(SDL_OpenAudioDevice) and Assigned(SDL_QueueAudio) then
    begin
      FillChar(Desired, SizeOf(Desired), 0);
      FillChar(Obtained, SizeOf(Obtained), 0);
      Desired.freq := MD_SAMPLE_RATE;
      Desired.format := AUDIO_S16LSB;
      Desired.channels := 2;
      Desired.samples := 1024;
      FAudioDevice := SDL_OpenAudioDevice(nil, 0, @Desired, @Obtained, 0);
      if FAudioDevice = 0 then
        WriteLn(StdErr, 'warning: audio disabled: ', SDLError)
      else
        SDL_PauseAudioDevice(FAudioDevice, 0);
    end;
  except
    Release;
    raise;
  end;
end;

procedure TMDFrontend.Release;
begin
  if FAudioDevice <> 0 then
  begin
    if Assigned(SDL_CloseAudioDevice) then SDL_CloseAudioDevice(FAudioDevice);
    FAudioDevice := 0;
  end;
  if FTexture <> nil then
  begin
    SDL_DestroyTexture(FTexture);
    FTexture := nil;
  end;
  if FRenderer <> nil then
  begin
    SDL_DestroyRenderer(FRenderer);
    FRenderer := nil;
  end;
  if FWindow <> nil then
  begin
    SDL_DestroyWindow(FWindow);
    FWindow := nil;
  end;
  if FInitialized then
  begin
    SDL_Quit;
    FInitialized := False;
  end;
end;

destructor TMDFrontend.Destroy;
begin
  Release;
  inherited Destroy;
end;

procedure TMDFrontend.ApplyInput;
begin
  FMachine.SetInput(1, FButtons[1]);
  FMachine.SetInput(2, FButtons[2]);
end;

procedure TMDFrontend.HandleKey(Scancode: LongInt; IsDown: Boolean; var Action: TMDFrontendAction);
var
  Port: Integer;
  Button: TMDButton;
  Mapped: Boolean;
begin
  Mapped := True;
  Port := 1;
  Button := Up;
  case Scancode of
    82: Button := Up;
    81: Button := Down;
    80: Button := Left;
    79: Button := Right;
    29: Button := A;
    27: Button := B;
    6: Button := C;
    40: Button := Start;
    4: Button := X;
    22: Button := Y;
    7: Button := Z;
    44: Button := Mode;
    12: begin Port := 2; Button := Up; end;
    14: begin Port := 2; Button := Down; end;
    13: begin Port := 2; Button := Left; end;
    15: begin Port := 2; Button := Right; end;
    17: begin Port := 2; Button := A; end;
    16: begin Port := 2; Button := B; end;
    54: begin Port := 2; Button := C; end;
    55: begin Port := 2; Button := Start; end;
    20: begin Port := 2; Button := X; end;
    26: begin Port := 2; Button := Y; end;
    8: begin Port := 2; Button := Z; end;
    43: begin Port := 2; Button := Mode; end;
  else
    Mapped := False;
  end;
  if Mapped then
  begin
    if IsDown then Include(FButtons[Port], Button)
    else Exclude(FButtons[Port], Button);
    Exit;
  end;
  if not IsDown then Exit;
  case Scancode of
    41: Action := faQuit;
    62: Action := faSaveState;
    63: Action := faLoadState;
    65: Action := faReset;
    68:
      if Assigned(SDL_SetWindowFullscreen) then
      begin
        FFullscreen := not FFullscreen;
        if FFullscreen then
          SDL_SetWindowFullscreen(FWindow, SDL_WINDOW_FULLSCREEN_DESKTOP)
        else
          SDL_SetWindowFullscreen(FWindow, 0);
      end;
  end;
end;

procedure TMDFrontend.PollEvents(out Action: TMDFrontendAction);
var
  Event: TSDL_Event;
  Next: TMDFrontendAction;
begin
  Action := faNone;
  while SDL_PollEvent(@Event) <> 0 do
  begin
    Next := faNone;
    case Event.type_ of
      SDL_QUITEV: Next := faQuit;
      SDL_KEYDOWN, SDL_KEYUP:
        if Event.key.repeat_ = 0 then
          HandleKey(Event.key.keysym.scancode, Event.type_ = SDL_KEYDOWN, Next);
      SDL_WINDOWEVENT:
        if (Event.window.event = SDL_WINDOWEVENT_FOCUS_LOST) then
        begin
          FButtons[1] := [];
          FButtons[2] := [];
        end;
    end;
    if (Next <> faNone) and (Action = faNone) then Action := Next;
  end;
  ApplyInput;
end;

procedure TMDFrontend.EnsureTexture;
begin
  if (FTextureWidth = FMachine.VDP.Width) and (FTextureHeight = FMachine.VDP.Height) then Exit;
  SDL_DestroyTexture(FTexture);
  FTexture := nil;
  FTextureWidth := FMachine.VDP.Width;
  FTextureHeight := FMachine.VDP.Height;
  FTexture := SDL_CreateTexture(FRenderer, SDL_PIXELFORMAT_ARGB8888,
    SDL_TEXTUREACCESS_STREAMING, FTextureWidth, FTextureHeight);
  if FTexture = nil then raise Exception.Create('SDL_CreateTexture: ' + SDLError);
end;

procedure TMDFrontend.QueueAudio;
var
  Bytes, Queued: LongWord;
  Silence: array of SmallInt;
begin
  if (FAudioDevice = 0) or (FMachine.Audio.SampleFrames = 0) then Exit;
  if Assigned(SDL_GetQueuedAudioSize) then
  begin
    Queued := SDL_GetQueuedAudioSize(FAudioDevice);
    { Skip a frame rather than let the sound fall behind the picture. }
    if Queued > MD_SAMPLE_RATE * 4 div 5 then Exit;
    if Queued = 0 then
    begin
      { Start, or restart after a gap, with 40 ms in hand. }
      Silence := nil;
      SetLength(Silence, MD_SAMPLE_RATE div 25 * 2);
      SDL_QueueAudio(FAudioDevice, @Silence[0], Length(Silence) * SizeOf(SmallInt));
    end;
  end;
  Bytes := FMachine.Audio.SampleFrames * 4;
  if SDL_QueueAudio(FAudioDevice, @FMachine.Audio.Samples[0], Bytes) <> 0 then
    raise Exception.Create('SDL_QueueAudio: ' + SDLError);
end;

procedure TMDFrontend.RunFrame;
var
  Now: LongWord;
  OutputW, OutputH, DestW, DestH: LongInt;
  ScaleFactor: Double;
  Dest: TSDL_Rect;
begin
  FMachine.RunFrame;
  QueueAudio;
  EnsureTexture;
  if SDL_UpdateTexture(FTexture, nil, @FMachine.VDP.Pixels[0],
    VDP_MAX_WIDTH * SizeOf(LongWord)) <> 0 then
    raise Exception.Create('SDL_UpdateTexture: ' + SDLError);
  SDL_GetRendererOutputSize(FRenderer, @OutputW, @OutputH);
  { Both widths fill the same part of a TV line, so 256-pixel modes stretch. }
  ScaleFactor := Min(OutputW / VDP_MAX_WIDTH, OutputH / FMachine.VDP.ActiveLines);
  DestW := Trunc(VDP_MAX_WIDTH * ScaleFactor);
  DestH := Trunc(FMachine.VDP.ActiveLines * ScaleFactor);
  Dest.x := (OutputW - DestW) div 2;
  Dest.y := (OutputH - DestH) div 2;
  Dest.w := DestW;
  Dest.h := DestH;
  SDL_SetRenderDrawColor(FRenderer, 0, 0, 0, 255);
  SDL_RenderClear(FRenderer);
  if SDL_RenderCopy(FRenderer, FTexture, nil, @Dest) <> 0 then
    raise Exception.Create('SDL_RenderCopy: ' + SDLError);
  SDL_RenderPresent(FRenderer);
  { Keep a fractional schedule: rounding each frame to whole milliseconds
    would run NTSC about 2% slow. }
  Now := SDL_GetTicks();
  FNextFrame := FNextFrame + 1000 / FMachine.FramesPerSecond;
  if Abs(FNextFrame - Now) > 100 then FNextFrame := Now;
  if FNextFrame > Now then SDL_Delay(Trunc(FNextFrame - Now));
end;

end.
