-- Behavioral timeline tests. Runs the shipping script against an in-memory
-- Resolve substitute; never launches Resolve or modifies a project.
local fh = assert(io.open(arg[1] or 'TypeTrack.lua', 'r'))
local source = fh:read('*a'):gsub('main%(%)[%s]*$', '')
fh:close()
local TESTS = [=[
local passes, failures = 0, 0
local function check(condition, label, detail)
  if condition then passes = passes + 1 else
    failures = failures + 1
    print('FAIL: '..label..(detail and (' -- '..tostring(detail)) or ''))
  end
end
local function copy(t)
  if type(t)~='table' then return t end
  local r={} for k,v in pairs(t) do r[k]=copy(v) end return r
end
local function equal(a,b)
  if type(a)~=type(b) then return false end
  if type(a)~='table' then return a==b end
  for k,v in pairs(a) do if not equal(v,b[k]) then return false end end
  for k in pairs(b) do if a[k]==nil then return false end end
  return true
end

-- Keep serialization in memory; import reads the exact document the real
-- generator wrote, so assertions are about observable output and topology.
local files, realOpen = {}, io.open
io.open = function(path,mode)
  if mode=='w' or mode=='wb' then
    local text=''
    return {write=function(_,s) text=text..s; files[path]=text; return true end,
      close=function() return true end}
  end
  return realOpen(path,mode)
end
os.remove = function(path) files[path]=nil; return true end
bmd = {wait=function() end}

local nextId=0
local function id(prefix) nextId=nextId+1; return prefix..nextId end
local function parseComp(text, fault)
  local env=setmetatable({ordered=function() return function(t) return t end end},
    {__index=function(_,name) return function(t) t._type=name; return t end end})
  local chunk=assert(loadstring('return '..text,'generated .setting'))
  setfenv(chunk,env)
  local doc=chunk()
  local comp={tools={}}
  for name,data in pairs(doc.Tools) do
    local tool={Name=name,data=data}
    comp.tools[name]=tool
    function tool:GetAttrs() return {TOOLS_Name=self.Name,TOOLS_RegID=self.data._type} end
    function tool:GetInput(key) return self.data.Inputs[key] and self.data.Inputs[key].Value end
    local function input(key)
      return {GetConnectedOutput=function()
        local entry=data.Inputs[key]
        local upstream=entry and comp.tools[entry.SourceOp]
        if not upstream then return nil end
        return {GetTool=function() return upstream end,
          GetAttrs=function() return {OUTS_ID=entry.Source or 'Output'} end}
      end}
    end
    function tool:FindInput(key) return input(key) end
    function tool:FindMainInput(index)
      if data._type=='Merge' then return input(index==1 and 'Background' or 'Foreground') end
      return input('Input')
    end
    function tool:GetInputList()
      local result={} for key in pairs(data.Inputs or {}) do result[key]=input(key) end return result
    end
    setmetatable(tool,{__index=function(_,key) return input(key) end})
  end
  function comp:FindTool(name) return self.tools[name] end
  function comp:GetToolList() return self.tools end
  if fault=='missing_mediaout' then comp.tools.MediaOut1=nil end
  if fault=='disconnected_mediaout' then comp.tools.MediaOut1.data.Inputs.Input=nil end
  if fault=='wrong_text_suffix' then
    local original=comp.tools.TT_Base.data.Inputs.StyledText.Value
    comp.tools.TT_Base.data.Inputs.StyledText.Value=original:sub(1,40)..' WRONG'
  end
  return comp
end

local function fixture(config)
  config=config or {}
  local t={uid=id('timeline'),start=86400,fps=24,
    marks={video={['in']=11,out=111},audio={['in']=7,out=91}},
    locks={video={false,false},audio={true},subtitle={false}},
    enabled={video={true,true},audio={true},subtitle={true}},
    tracks={video={{},{}},audio={{}},subtitle={{}}},
    calls={},inserted={},deleted={},logs={},config=config,dest=2,
    page='edit',tc='01:00:01:00'}
  local function count(name)
    t.calls[name]=(t.calls[name] or 0)+1
    return t.calls[name]
  end
  function t:item(a,b,text,kind)
    local it={uid=id('item'),a=a,b=b,text=text,kind=kind,comps={},imports=0,active=1}
    function it:GetUniqueId() return self.uid end
    function it:GetStart() return self.a end
    function it:GetEnd() return self.b end
    function it:GetDuration() return self.b-self.a end
    function it:GetName() return self.text end
    function it:SetName(v) self.text=v; return true end
    function it:SetClipColor(v) self.color=v; return true end
    function it:GetFusionCompCount() return #self.comps end
    function it:GetFusionCompNameList()
      local names={} for i=1,#self.comps do names[i]='Composition '..i end return names
    end
    function it:GetFusionCompByIndex(i) return self.comps[i] end
    function it:GetFusionCompByName(name) return self.comps[tonumber(name:match('%d+')) or 1] end
    function it:LoadFusionCompByName(name)
      self.active=tonumber(name:match('%d+')) or 1
      return self.comps[self.active]
    end
    function it:ImportFusionComp(path)
      self.imports=self.imports+1
      local which=count('import')
      if config.import_throws then error('injected import exception') end
      if config.import_fails or (config.second_output_import_fails and t.calls.insert==3) then return nil end
      if config.import_delay and self.imports<config.import_delay then return {} end
      local comp=parseComp(assert(files[path],'missing serialized comp'),config.comp_fault)
      if config.import_adds_comp then table.insert(self.comps,comp) else self.comps={comp} end
      self.active=#self.comps
      return comp
    end
    return it
  end
  t.tracks.video[1]={t:item(86400,86640,'Source','source')}
  t.tracks.audio[1]={t:item(86400,86640,'Audio','source')}
  t.tracks.subtitle[1]={t:item(86424,86448,'Hello.','subtitle'),t:item(86472,86496,'World.','subtitle')}
  function t:GetUniqueId() return self.uid end
  function t:GetName() return 'Scratch timeline' end
  function t:GetStartFrame() return self.start end
  function t:GetEndFrame()
    local finish=self.start
    for _,tracks in pairs(self.tracks) do for _,items in ipairs(tracks) do
      for _,item in ipairs(items) do finish=math.max(finish,item.b) end
    end end
    return finish
  end
  function t:GetSetting(key)
    if key=='timelineFrameRate' then return tostring(self.fps) end
    if key=='timelineResolutionWidth' then return '1920' end
    if key=='timelineResolutionHeight' then return '1080' end
    return ''
  end
  function t:GetTrackCount(kind) return #self.tracks[kind] end
  function t:GetTrackName(kind,i) return kind..i end
  function t:GetItemListInTrack(kind,i)
    count('enumerate')
    return self.tracks[kind][i]
  end
  function t:GetCurrentVideoItem() return self.tracks.video[1][1] end
  function t:GetCurrentTimecode() return self.tc end
  function t:SetCurrentTimecode(v) self.tc=v; return true end
  function t:GetMarkInOut()
    local n=count('read_marks')
    if config.mark_read_throws and n==config.mark_read_throws then error('injected mark read exception') end
    if config.mark_read_nil and n==config.mark_read_nil then return nil end
    return copy(self.marks)
  end
  function t:SetMarkInOut(a,b,kind)
    local n=count('set_marks')
    if kind=='video' and a==11 and b==111 then
      if config.restore_marks_false then return false end
      if config.restore_marks_noop then return true end
    end
    if config.mark_set_throws and n==config.mark_set_throws then error('injected mark write exception') end
    if config.mark_set_false and n==config.mark_set_false then return false end
    if config.mark_set_noop and n==config.mark_set_noop then return true end
    kind=kind or 'all'
    if kind=='all' then self.marks.video={['in']=a,out=b}; self.marks.audio={['in']=a,out=b}
    else self.marks[kind]={['in']=a,out=b} end
    if config.set_returns_false_after_success then return false end
    return true
  end
  function t:ClearMarkInOut(kind)
    local n=count('clear_marks')
    if config.clear_all_refused and kind=='all' then return false end
    if config.clear_all_throws and kind=='all' then error('unsupported combined clear') end
    if config.clear_never_changes then return true end
    if config.clear_audio_refused and kind=='audio' then return false end
    if config.clear_partial and kind=='all' then self.marks.video=nil; return true end
    if config.clear_marks_false and n==config.clear_marks_false then return false end
    if not kind or kind=='all' then self.marks={}
    else self.marks[kind]=nil end
    if config.clear_returns_false_after_success then return false end
    return true
  end
  function t:GetIsTrackLocked(kind,i) return self.locks[kind][i] end
  function t:SetTrackLock(kind,i,val)
    local n=count('set_lock')
    if config.restore_lock_false and kind=='video' and i==1 and val==false then return false end
    if config.lock_throws and n==config.lock_throws then error('injected lock exception') end
    if config.lock_false and n==config.lock_false then return false end
    if self.locks[kind][i]~=val then
      local changed=count('lock_transition')
      if config.lock_noop and changed==config.lock_noop then return true end
    end
    self.locks[kind][i]=val; return true
  end
  function t:SetTrackEnable(kind,i,val) self.enabled[kind][i]=val; return true end
  function t:GetIsTrackEnabled(kind,i) return self.enabled[kind][i] end
  function t:InsertFusionCompositionIntoTimeline()
    local n=count('insert')
    if config.insert_throws and n==config.insert_throws then error('injected insert exception') end
    if self.locks.video[self.dest] or (config.insert_nil and n==config.insert_nil) then return nil end
    local marks=self.marks.video or {['in']=0,out=119}
    local a,b=self.start+marks['in'],self.start+marks.out+1
    if config.probe_at_playhead and n==1 then a=self.start+24;b=a+24 end
    if config.wrong_position and n==config.wrong_position then a=a+1;b=b+1 end
    if config.oversize and n==config.oversize then b=a+1756*60*self.fps end
    local duration=b-a
    -- Model ripple insert into every unlocked track. Crossing source clips
    -- become two pieces; downstream clips move by the inserted duration.
    for kind,tracks in pairs(self.tracks) do for i,items in ipairs(tracks) do
      if not self.locks[kind][i] then
        for j=#items,1,-1 do
          local old=items[j]
          if old.a>=a then old.a=old.a+duration;old.b=old.b+duration
          elseif old.b>a then
            local tail=self:item(a+duration,old.b+duration,old.text,old.kind)
            old.b=a; table.insert(items,j+1,tail)
          end
        end
      end
    end end
    local it=self:item(a,b,'Fusion Composition','generated')
    -- Real generators initially have an empty composition.
    it.comps={{FindTool=function() return nil end,GetToolList=function() return {} end}}
    table.insert(self.tracks.video[self.dest],it)
    table.insert(self.inserted,it)
    return it
  end
  function t:DeleteClips(items,ripple)
    local n=count('delete')
    if config.delete_throws and n==config.delete_throws then error('injected delete exception') end
    if config.delete_false and n==config.delete_false then return false end
    if config.delete_noop and n==config.delete_noop then return true end
    if config.delete_always_false then return false end
    if config.delete_fails_after_probe and n>=2 then return false end
    for _,target in ipairs(items) do
      for _,tracks in pairs(self.tracks) do for _,existing in ipairs(tracks) do
        for i=#existing,1,-1 do if existing[i].uid==target.uid then
          table.remove(existing,i);table.insert(self.deleted,target.uid)
        end end
      end end
    end
    return true
  end
  function t:sourceState()
    local result={}
    for _,kind in ipairs({'video','audio','subtitle'}) do
      for i,items in ipairs(self.tracks[kind]) do if not (kind=='video' and i==self.dest) then
        for _,it in ipairs(items) do result[#result+1]={kind,i,it.uid,it.a,it.b,it.text} end
      end end
    end
    return result
  end
  t.before={marks=copy(t.marks),locks=copy(t.locks),source=t:sourceState()}
  local project={GetCurrentTimeline=function() return t end,GetSetting=function(_,key) return t:GetSetting(key) end}
  resolve={GetProjectManager=function() return {GetCurrentProject=function() return project end} end,
    OpenPage=function(_,page) t.page=page; return true end,
    GetCurrentPage=function() return t.page end}
  return t
end
local function options()
  return {subtitleTrack=1,range=RANGE_WHOLE,maxWords=32,maxChars=220,
    maxSeconds=15,gapSeconds=0.7,preset='Editorial',color='Red',look='None',
    background='Transparent',centerText=true,autoFit=true,hideSubs=false}
end
local function run(t,opts)
  local ok,success,msg=pcall(generate,opts or options(),function(s) table.insert(t.logs,s) end)
  check(ok,'generate catches failures and returns a result',success)
  return ok and success or false,msg or success
end
local function restored(t,label)
  check(equal(t.marks,t.before.marks),label..': In/Out restored')
  check(equal(t.locks,t.before.locks),label..': track locks restored')
  check(equal(t:sourceState(),t.before.source),label..': source footage/audio/subtitles unchanged')
end
local function outputAt(t,a,b,text)
  for _,it in ipairs(t.tracks.video[t.dest]) do
    if it.a==a and it.b==b then
      local comp=it.comps[it.active]
      local base=comp and comp:FindTool('TT_Base')
      if base and base:GetInput('StyledText')==text then return true end
    end
  end
  return false
end

do
  local t=fixture()
  local success,msg=run(t)
  check(success,'normal generation succeeds',msg)
  check(#t.tracks.video[2]==2,'normal generation leaves only two intended output clips')
  check(outputAt(t,86424,86448,'Hello.'),'first event keeps its exact subtitle interval')
  check(outputAt(t,86472,86496,'World.'),'second event keeps its exact subtitle interval')
  restored(t,'normal generation')
  -- Same live script, same timeline: editor deletes generated clips and replaces
  -- subtitles, then presses Generate again. No cached timeline/subtitle data.
  t.tracks.video[2]={}
  t.tracks.subtitle[1]={t:item(86500,86536,'Replacement quote.','subtitle')}
  t.before.source=t:sourceState()
  success,msg=run(t)
  check(success,'second generation on same timeline succeeds',msg)
  check(#t.tracks.video[2]==1 and outputAt(t,86500,86536,'Replacement quote.'),
    'second generation uses current subtitle text, timing and extent')
  restored(t,'repeat generation')
end

for _,fault in ipairs({
  {name='probe mark rejected',config={mark_set_false=1}},
  {name='probe marks silently ignored',config={mark_set_noop=1}},
  {name='probe mark write throws',config={mark_set_throws=1}},
  {name='probe insert returns nil',config={insert_nil=1}},
  {name='probe insert throws',config={insert_throws=1}},
  {name='probe has gigantic duration',config={oversize=1}},
  {name='probe in wrong position',config={wrong_position=1}},
  {name='probe ignores marks and lands inside source footage',config={probe_at_playhead=true}},
  {name='output has gigantic duration',config={oversize=2}},
  {name='output in wrong position',config={wrong_position=2}},
  {name='output import fails',config={import_fails=true}},
  {name='output import throws',config={import_throws=true}},
  {name='output missing MediaOut',config={comp_fault='missing_mediaout'}},
  {name='output MediaOut disconnected',config={comp_fault='disconnected_mediaout'}},
  {name='output insert returns nil',config={insert_nil=2}},
  {name='output insert throws',config={insert_throws=2}},
  {name='lock write throws',config={lock_throws=1}},
  {name='lock write rejected',config={lock_false=1}},
  {name='lock write silently ignored',config={lock_noop=1}},
}) do
  local t=fixture(fault.config)
  local success,msg=run(t)
  check(not success,fault.name..': run stops',msg)
  check(#t.tracks.video[2]==0,fault.name..': no blank or invalid output remains')
  restored(t,fault.name)
end

for _,fault in ipairs({
  {name='mark snapshot unavailable',config={mark_read_nil=1}},
  {name='mark snapshot throws',config={mark_read_throws=1}},
}) do
  local t=fixture(fault.config)
  local success,msg=run(t)
  check(not success,fault.name..': run stops',msg)
  check(not t.calls.insert,fault.name..': no insertion is attempted')
  restored(t,fault.name)
end

do
  local t=fixture({delete_always_false=true})
  local success,msg=run(t)
  check(not success,'failed probe cleanup stops generation',msg)
  check(t.calls.insert==1,'failed probe cleanup cannot proceed to typography')
  check(type(msg)=='string' and (msg:lower():find('remov') or msg:lower():find('delet')),
    'failed probe cleanup reports the leftover clip',msg)
  restored(t,'unremovable probe')
end

do
  local t=fixture({delete_noop=1})
  local success,msg=run(t)
  check(not success,'lying deletion result is detected',msg)
  check(t.calls.insert==1,'lying deletion does not permit generation')
  check(#t.tracks.video[2]==0,'cleanup retries and removes the probe after a lying deletion')
  restored(t,'lying deletion')
end

for _,config in ipairs({{delete_false=1},{delete_throws=1}}) do
  local t=fixture(config)
  local success,msg=run(t)
  check(not success,'failed first probe deletion stops the run',msg)
  check(#t.tracks.video[2]==0,'protected cleanup removes the probe after transient deletion failure')
  restored(t,'transient probe deletion failure')
end

do
  local t=fixture({import_fails=true,delete_fails_after_probe=true})
  local success,msg=run(t)
  check(not success,'unremovable failed output is reported as failure',msg)
  check(#t.tracks.video[2]==1,'test establishes that failed output cleanup really left a clip')
  check(type(msg)=='string' and msg:find('CLEANUP NEEDS ATTENTION',1,true),
    'unremovable output gets an explicit cleanup warning',msg)
  restored(t,'unremovable failed output')
end

for _,config in ipairs({{restore_marks_false=true},{restore_marks_noop=true}}) do
  local t=fixture(config)
  local success,msg=run(t)
  check(not success,'failed mark restoration prevents a success report',msg)
  check(not equal(t.marks,t.before.marks),'test establishes original video marks were not restored')
  check(equal(t.marks.audio,t.before.marks.audio),'audio marks restored despite video mark restoration failure')
  check(equal(t.locks,t.before.locks),'locks restored despite mark restoration failure')
  check(type(msg)=='string' and msg:find('CLEANUP NEEDS ATTENTION',1,true),
    'failed mark restoration produces cleanup warning',msg)
end

do
  local t=fixture({restore_lock_false=true})
  local success,msg=run(t)
  check(not success,'failed lock restoration prevents a success report',msg)
  check(equal(t.marks,t.before.marks),'marks restored despite a lock restoration failure')
  check(t.locks.video[2]==t.before.locks.video[2] and equal(t.locks.audio,t.before.locks.audio)
    and equal(t.locks.subtitle,t.before.locks.subtitle),'remaining track locks restored after one failure')
  check(type(msg)=='string' and msg:find('CLEANUP NEEDS ATTENTION',1,true),
    'failed lock restoration produces cleanup warning',msg)
end

for _,marks in ipairs({{}, {audio={['in']=5,out=50}}}) do
  local t=fixture()
  t.marks=copy(marks); t.before.marks=copy(marks)
  local success,msg=run(t)
  check(success,'generation accepts absent video In/Out marks',msg)
  restored(t,'absent original video marks')
end

for _,placement in ipairs({{86424,86448,'overlapping'},{86550,86574,'downstream'}}) do
  local t=fixture()
  local prior=t:item(placement[1],placement[2],'Existing title','existing')
  t.tracks.video[2]={prior}
  local success,msg=run(t)
  check(not success,placement[3]..' destination content prevents destructive insertion',msg)
  check(#t.tracks.video[2]==1 and prior.a==placement[1] and prior.b==placement[2],
    placement[3]..' existing destination clip is preserved')
  restored(t,placement[3]..' preflight refusal')
end

for _,interval in ipairs({
  {86424,86424,'zero-length subtitle'},
  {86448,86424,'reversed subtitle'},
  {86424,86424+1756*60*24,'giant subtitle'},
  {86399,86424,'subtitle before timeline start'},
  {86424.5,86448,'fractional subtitle frame'},
  {86424,math.huge,'infinite subtitle frame'},
}) do
  local t=fixture()
  t.tracks.subtitle[1]={t:item(interval[1],interval[2],'Malformed.','subtitle')}
  t.before.source=t:sourceState()
  local success,msg=run(t)
  check(not success,interval[3]..': rejected',msg)
  check(not t.calls.insert,interval[3]..': rejected before timeline mutation')
  restored(t,interval[3])
end

do
  local t=fixture({comp_fault='wrong_text_suffix'})
  t.tracks.subtitle[1]={t:item(86424,86544,
    'The first forty characters are identical but this ending is correct.','subtitle')}
  t.before.source=t:sourceState()
  local success,msg=run(t)
  check(not success,'import verification checks text beyond the first forty characters',msg)
  check(#t.tracks.video[2]==0,'stale text output is removed')
  restored(t,'stale text import')
end

do
  local t=fixture({import_delay=3})
  local success,msg=run(t)
  check(success,'transient Fusion import delay is retried successfully',msg)
  check(outputAt(t,86424,86448,'Hello.') and outputAt(t,86472,86496,'World.'),
    'retried imports produce correct active compositions')
  restored(t,'delayed import')
end

do
  local t=fixture({import_adds_comp=true})
  local success,msg=run(t)
  check(success,'Resolve versions that append compositions are supported',msg)
  check(outputAt(t,86424,86448,'Hello.') and outputAt(t,86472,86496,'World.'),
    'complete imported composition becomes active instead of empty index one')
  restored(t,'appended composition import')
end

do
  local t=fixture({second_output_import_fails=true})
  local success,msg=run(t)
  check(not success,'partial generation reports failure',msg)
  check(#t.tracks.video[2]==1 and outputAt(t,86424,86448,'Hello.'),
    'partial generation retains valid first output and removes failed second output')
  check(type(msg)=='string' and not msg:lower():find('nothing was written',1,true),
    'partial failure does not claim nothing was written',msg)
  restored(t,'partial generation')
end


-- December screenshots: clearing marks aborts every range mode before insertion.
for _,config in ipairs({
  {clear_all_refused=true}, {clear_all_throws=true},
  {clear_returns_false_after_success=true}, {set_returns_false_after_success=true},
  {clear_partial=true},
}) do
  local t=fixture(config)
  local success,msg=run(t)
  check(success,'verified mark state permits compatible API responses',msg)
  check(#t.tracks.video[2]==2,'compatible mark operations produce expected output count')
  restored(t,'compatible mark responses')
end
for _,config in ipairs({{clear_never_changes=true},
                        {clear_all_refused=true,clear_audio_refused=true}}) do
  local t=fixture(config)
  local success,msg=run(t)
  check(not success,'uncleared marks prevent generation',msg)
  check(not t.calls.insert,'uncleared marks never reach insertion')
  check(type(msg)=='string' and msg:find('Could not clear timeline In/Out points',1,true),
    'clearing error names the actual failing step',msg)
  restored(t,'uncleared mark failure')
end
do
  local t=fixture({clear_all_refused=true})
  t.marks={}; t.before.marks={}
  local success,msg=run(t)
  check(success,'already-empty marks do not require a successful clear return',msg)
  restored(t,'already-empty marks')
end
-- Unknown state must never be mistaken for a successfully cleared range.
do
  local t=fixture({mark_read_nil=2})
  local success,msg=run(t)
  check(not success and not t.calls.insert,'unreadable pre-insert marks fail closed',msg)
  restored(t,'unreadable clear verification')
end

check(next(files)==nil,'temporary setting documents are cleaned up after all runs')
print(string.format('\nTimeline regressions: %d passed, %d failed',passes,failures))
if failures>0 then error(string.format('%d timeline regressions failed',failures)) end
]=]
assert(loadstring(source..TESTS,'TypeTrack timeline regressions'))()
