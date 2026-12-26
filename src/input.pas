{ Mega Drive controller I/O adapted from RetroMul's MD.Console unit.
  Copyright (c) 2026 HemulGM. MIT licence.
  See third_party/licenses/RetroMul-MIT.txt and NOTICE. }
unit input;

{$mode objfpc}{$H+}

interface

uses
  savestate;

type
  TMDButton = (Up, Down, Left, Right, A, B, C, Start, X, Y, Z, Mode);
  TMDButtons = set of TMDButton;

  TMDInput = class
  private
    FButtons: array[1..2] of TMDButtons;
    FIO: array[0..15] of Byte;
    FTH: array[1..2] of Boolean;
    FStrobes: array[1..2] of Integer;
    FPadTimeout: array[1..2] of Int64;
    FTime: Int64;
    FMasterClock: Integer;
    procedure SetPadTH(Port: Integer; Value: Boolean);
  public
    constructor Create;
    procedure Reset;
    procedure SetInput(Port: Integer; Buttons: TMDButtons);
    procedure Advance(Time: Int64; MasterClock: Integer);
    function ReadPad(Port: Integer): Byte;
    function ReadIO(Index: Integer): Byte;
    procedure WriteIO(Index: Integer; Value: Byte);
    procedure SyncState(S: TStateIO);
  end;

implementation

constructor TMDInput.Create;
begin
  inherited Create;
  Reset;
end;

procedure TMDInput.Reset;
var
  I: Integer;
begin
  FillChar(FIO, SizeOf(FIO), 0);
  FillChar(FStrobes, SizeOf(FStrobes), 0);
  FillChar(FPadTimeout, SizeOf(FPadTimeout), 0);
  for I := 1 to 2 do
  begin
    FButtons[I] := [];
    FTH[I] := True;
  end;
  FIO[1] := $7F;
  FIO[2] := $7F;
  FTime := 0;
  FMasterClock := 53693175;
end;

procedure TMDInput.SetInput(Port: Integer; Buttons: TMDButtons);
begin
  if (Port >= 1) and (Port <= 2) then FButtons[Port] := Buttons;
end;

procedure TMDInput.Advance(Time: Int64; MasterClock: Integer);
begin
  FTime := Time;
  FMasterClock := MasterClock;
end;

function TMDInput.ReadPad(Port: Integer): Byte;

  function Released(Button: TMDButton; Bit: Integer): Byte;
  begin
    if Button in FButtons[Port] then Result := 0
    else Result := 1 shl Bit;
  end;

begin
  if FTime >= FPadTimeout[Port] then FStrobes[Port] := 0;
  if FTH[Port] then
  begin
    Result := $40 or Released(B, 4) or Released(C, 5);
    if FStrobes[Port] = 3 then
      Result := Result or Released(Z, 0) or Released(Y, 1) or
        Released(X, 2) or Released(Mode, 3)
    else
      Result := Result or Released(Up, 0) or Released(Down, 1) or
        Released(Left, 2) or Released(Right, 3);
  end
  else
  begin
    Result := Released(A, 4) or Released(Start, 5);
    if FStrobes[Port] = 3 then Result := Result or $F
    else if FStrobes[Port] <> 2 then
      Result := Result or Released(Up, 0) or Released(Down, 1);
  end;
  Result := (Result and not FIO[Port + 3]) or (FIO[Port] and FIO[Port + 3]);
end;

function TMDInput.ReadIO(Index: Integer): Byte;
begin
  if (Index < 0) or (Index > 15) then Result := $FF
  else if (Index = 1) or (Index = 2) then Result := ReadPad(Index)
  else if Index = 3 then Result := $7F
  else Result := FIO[Index];
end;

procedure TMDInput.SetPadTH(Port: Integer; Value: Boolean);
begin
  if FTime >= FPadTimeout[Port] then FStrobes[Port] := 0;
  if Value and not FTH[Port] then
  begin
    FStrobes[Port] := (FStrobes[Port] + 1) and 3;
    FPadTimeout[Port] := FTime + Int64(FMasterClock) * 3 div 2000;
  end;
  FTH[Port] := Value;
end;

procedure TMDInput.WriteIO(Index: Integer; Value: Byte);
var
  Port: Integer;
  NewTH: Boolean;
begin
  if (Index < 0) or (Index > 15) then Exit;
  FIO[Index] := Value;
  if Index in [1, 2, 4, 5] then
  begin
    Port := Index;
    if Port > 3 then Dec(Port, 3);
    NewTH := ((FIO[Port + 3] and $40) = 0) or ((FIO[Port] and $40) <> 0);
    SetPadTH(Port, NewTH);
  end;
end;

procedure TMDInput.SyncState(S: TStateIO);
begin
  S.Section('input');
  S.Block(FButtons, SizeOf(FButtons));
  S.Block(FIO, SizeOf(FIO));
  S.Block(FTH, SizeOf(FTH));
  S.Block(FStrobes, SizeOf(FStrobes));
  S.Block(FPadTimeout, SizeOf(FPadTimeout));
  S.I64(FTime);
  S.I(FMasterClock);
end;

end.
