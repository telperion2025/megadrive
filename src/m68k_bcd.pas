{ Packed-BCD arithmetic ported from PaCifiST's Atari ST 68000 routines.
  Copyright (c) 1996-1998 the PaCifiST contributors. Apache License 2.0.
  See third_party/licenses/Apache-2.0.txt and NOTICE. }
unit m68k_bcd;

{$mode objfpc}{$H+}{$Q-}{$R-}

interface

function IsPackedBcd(Value: LongWord): Boolean; inline;
function PacifistBcd(Dst, Src: LongWord; IsAdd, X: Boolean;
  out C, V: Boolean): LongWord;

implementation

function IsPackedBcd(Value: LongWord): Boolean; inline;
begin
  Result := ((Value and $0F) <= 9) and (((Value shr 4) and $0F) <= 9);
end;

function PacifistBcd(Dst, Src: LongWord; IsAdd, X: Boolean;
  out C, V: Boolean): LongWord;
var
  Lo, Hi, Res, VTmp: LongWord;
begin
  Dst := Dst and $FF;
  Src := Src and $FF;
  if IsAdd then
  begin
    Lo := (Src and $0F) + (Dst and $0F) + Ord(X);
    Res := (Src and $F0) + (Dst and $F0);
    VTmp := not Lo;
    C := False;
    if Lo > 9 then Inc(Lo, 6);
    Res := Res + Lo;
    if Res > $9F then
    begin
      C := True;
      Inc(Res, $60);
    end;
  end
  else
  begin
    Lo := (Dst and $0F) - (Src and $0F) - Ord(X);
    Hi := (Dst and $F0) - (Src and $F0);
    VTmp := not Lo;
    C := False;
    if Lo > 9 then
    begin
      Dec(Lo, 6);
      Dec(Hi, $10);
    end;
    Lo := Lo and $0F;
    Res := Hi + Lo;
    if (Res and $1F0) > $90 then
    begin
      C := True;
      Dec(Res, $60);
    end;
  end;
  Res := Res and $FF;
  V := ((VTmp and Res) and $80) <> 0;
  Result := Res;
end;

end.
