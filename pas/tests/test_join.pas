{ poathread: Join twice from the main thread, on a thread that ends before it
  and on one that ends after; the second must not wait. A watcher ends the
  test if one does. }
program test_join;

{$mode objfpc}{$H+}

uses
  {$ifdef unix}cthreads,{$endif} poalast, Classes, SysUtils, poathread;

type
  TNap = class(TJoinThread)
    Ms: Integer;
    procedure Execute; override;
  end;
  TWatch = class(TThread)
    procedure Execute; override;
  end;

procedure TNap.Execute;
begin
  if Ms > 0 then Sleep(Ms);
end;

procedure TWatch.Execute;
begin
  Sleep(20000);
  WriteLn('FAIL: test_join, a Join that does not return');
  Flush(Output);
  Halt(1);
end;

var
  w: TWatch;
  t: TNap;
  i: Integer;
begin
  w := TWatch.Create(True);
  w.FreeOnTerminate := False;
  w.Start;
  for i := 0 to 19 do
  begin
    t := TNap.Create(True);
    t.Ms := (i and 1) * 5;
    t.Start;
    t.Join;
    t.Join;
    t.Free;
  end;
  WriteLn('test_join: 20 threads, each waited for twice');
end.
