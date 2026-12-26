program mkbootrom;

{$mode objfpc}{$H+}

uses
  SysUtils, Classes, bootrom;

var
  Data: TBytes;
  Stream: TFileStream;

begin
  if ParamCount <> 1 then
  begin
    WriteLn('usage: mkbootrom <output.bin>');
    Halt(2);
  end;
  BuildBootROM(Data);
  Stream := TFileStream.Create(ParamStr(1), fmCreate);
  try
    Stream.WriteBuffer(Data[0], Length(Data));
  finally
    Stream.Free;
  end;
end.
