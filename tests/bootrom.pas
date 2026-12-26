unit bootrom;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes;

procedure BuildBootROM(var Data: TBytes);

implementation

procedure EmitWord(var Data: TBytes; var PC: Integer; Value: Word);
begin
  Data[PC] := Value shr 8;
  Data[PC + 1] := Value and $FF;
  Inc(PC, 2);
end;

procedure EmitMoveImmAbs(var Data: TBytes; var PC: Integer; Value: Word; Address: Cardinal);
begin
  EmitWord(Data, PC, $33FC);
  EmitWord(Data, PC, Value);
  EmitWord(Data, PC, Address shr 16);
  EmitWord(Data, PC, Address and $FFFF);
end;

procedure BuildBootROM(var Data: TBytes);
var
  PC, I: Integer;
begin
  SetLength(Data, $10000);
  FillChar(Data[0], Length(Data), 0);
  Data[0] := $00; Data[1] := $FF; Data[2] := $00; Data[3] := $00;
  Data[4] := $00; Data[5] := $00; Data[6] := $02; Data[7] := $00;
  Data[$100] := Ord('S'); Data[$101] := Ord('E'); Data[$102] := Ord('G'); Data[$103] := Ord('A');
  PC := $200;
  EmitMoveImmAbs(Data, PC, $8144, $C00004);
  EmitMoveImmAbs(Data, PC, $8200, $C00004);
  EmitMoveImmAbs(Data, PC, $8407, $C00004);
  EmitMoveImmAbs(Data, PC, $8700, $C00004);
  EmitMoveImmAbs(Data, PC, $8C00, $C00004);
  EmitMoveImmAbs(Data, PC, $8D3F, $C00004);
  EmitMoveImmAbs(Data, PC, $8F02, $C00004);
  EmitMoveImmAbs(Data, PC, $4000, $C00004);
  EmitMoveImmAbs(Data, PC, $0000, $C00004);
  EmitMoveImmAbs(Data, PC, $0001, $C00000);
  EmitMoveImmAbs(Data, PC, $4020, $C00004);
  EmitMoveImmAbs(Data, PC, $0000, $C00004);
  EmitMoveImmAbs(Data, PC, $1122, $C00000);
  EmitMoveImmAbs(Data, PC, $3344, $C00000);
  EmitMoveImmAbs(Data, PC, $5566, $C00000);
  EmitMoveImmAbs(Data, PC, $7788, $C00000);
  EmitMoveImmAbs(Data, PC, $C000, $C00004);
  EmitMoveImmAbs(Data, PC, $0000, $C00004);
  EmitMoveImmAbs(Data, PC, $0000, $C00000);
  EmitMoveImmAbs(Data, PC, $000E, $C00000);
  EmitMoveImmAbs(Data, PC, $00E0, $C00000);
  EmitMoveImmAbs(Data, PC, $0E00, $C00000);
  EmitWord(Data, PC, $60FE);
  for I := PC to Length(Data) - 1 do Data[I] := 0;
end;

end.
