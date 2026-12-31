{ Ported from PJA's pas/pjathread.pas via PMPA (pas/pmpathread.pas).

  Threads the main thread can wait for without a nap.

  FreePascal's TThread.WaitFor, on Unix and called from the main thread,
  polls: CheckSynchronize(100) until the thread is finished, and nothing
  wakes that wait when a thread merely ends. So it returned up to 100 ms
  after the thread did. The command works on the main thread too (one file,
  or the last of several) and waits there for the other workers and the
  committer: in PJA, `pja a -th 2` on a 15 KB photo took 110 ms instead of
  33 because of it.

  TJoinThread sets an event once the thread is done (DoTerminate, which
  the RTL calls after setting Finished), and Join waits for it before
  WaitFor, which then joins at once. Only the waiting changes: no value. }
unit poathread;

{$I poa.inc}
{$ifopt R-}{$fatal poathread: range checks ($R+) are mandatory}{$endif}
{$ifopt Q-}{$fatal poathread: overflow checks ($Q+) are mandatory}{$endif}

interface

uses Classes;

type
  TJoinThread = class(TThread)
  private
    doneEvent: PRTLEvent;
  protected
    procedure DoTerminate; override;
  public
    { makes the event: nothing may raise in a constructor before TThread's
      own, whose Destroy would then break every later thread (PJA, 0.9.26) }
    class function NewInstance: TObject; override;
    destructor Destroy; override;
    { WaitFor without its 100 ms naps; only for a thread that was started }
    procedure Join;
  end;

implementation

class function TJoinThread.NewInstance: TObject;
var
  event: PRTLEvent;
begin
  { before the thread exists: started at once, it may end before the
    constructor returns }
  event := RTLEventCreate;
  try
    Result := inherited NewInstance;
  except
    RTLEventDestroy(event);
    raise;
  end;
  TJoinThread(Result).doneEvent := event;
end;

destructor TJoinThread.Destroy;
begin
  inherited Destroy;
  if doneEvent <> nil then RTLEventDestroy(doneEvent);
  doneEvent := nil;
end;

procedure TJoinThread.DoTerminate;
begin
  inherited DoTerminate;
  RTLEventSetEvent(doneEvent);
end;

procedure TJoinThread.Join;
begin
  { waiting clears the event: set again, or a second Join (a cleanup after
    an exception) would wait for ever }
  if GetCurrentThreadID = MainThreadID then
  begin
    RTLEventWaitFor(doneEvent);
    RTLEventSetEvent(doneEvent);
  end;
  WaitFor;
end;

end.
