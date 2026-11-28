local GIT_PLUGIN =
{
	name = "Git plugin",
	description = "Plugin to use git functionality out of zbs",
	author = "J.Jørgen von Bargen",
}
local wx=require"wx"
--------------------------------------------------
-- common shortcuts
--------------------------------------------------
local sprintf=string.format
local push=table.insert
local join=table.concat

--
-- helper mt to autocreate entries in table
--
local mt_autocreate={}
mt_autocreate.__index=function(t,k) local v=setmetatable({},mt_autocreate) rawset(t,k,v) return v end

--------------------------------------------------
-- common utility/debug functions
--------------------------------------------------
local function gettime()
	return wx.wxGetLocalTimeMillis():ToDouble()*0.001
end

local DIRSEP=package.config:sub(1,1)
local function quoteunix(path)
	return "'"..path:gsub("'","'\\''").."'"
end
local function quotedos(path)
	return '"'..path:gsub('"','""')..'"'
end
local quotepath=({['\\']=quotedos,['/']=quoteunix})[DIRSEP] or error("no quote function for DIRSEP='"..DIRSEP.."'")
local echostatus=({['\\']="&& echo %ERRORLEVEL%",['/']="; echo $?"})[DIRSEP] or error("no echostatus for DIRSEP='"..DIRSEP.."'")


local function quoteshell(value)
	if type(value)=="table" then
		local q={}
		for k,v in ipairs(value) do
			q[k]=quotepath(v)
		end
		return join(q,' ')
	end
	return quotepath(value)
end

local function add(t,k)
	if rawget(t,k) then return end
	push(t,k) t[k]=#t
end


-----------------------------------------------------
-- read config values
-----------------------------------------------------
local config_git=ide.config.git or {}
local verbose=config_git.verbose or 0			-- 0 only errors
local path_to_diff_tool = config_git.diff -- or 'meld'

-----------------------------------------------------
-- load submodules without clobbering global packages
-- cannot use require else ZBS will get confused
-----------------------------------------------------

local source=debug.getinfo(1,"S").source:gsub("^@","")
local sourcedir=source:gsub("\\","/"):gsub("(.*)/.*","%1"):gsub("^~",os.getenv("HOME") or ".")
io.write(">"..sourcedir.."<\n")io.flush()
local utils=dofile(sourcedir.."/utils.lua")

local zbs_git_plugin_id = ID("git.zbs_git_plugin")

-- configuration
-- Set ide.config.git.diff in user.lua to configure an external diff tool.

--path_to_diff_tool='"C:\\Program Files\\TortoiseGit\\bin\\TortoiseUDiff.exe"'


-- consts..
-- calculate unique IDs
local ID_REFRESH = ID("git.action.refresh")
local ID_UPDATE  = ID("git.action.update")
local ID_PUSH    = ID("git.action.push")
local ID_COMMIT  = ID("git.action.commit")
local ID_REVERT  = ID("git.action.revert")
local ID_ADD     = ID("git.action.add")
local ID_DELETE  = ID("git.action.delete")
local ID_RESOLVE = ID("git.action.resolve")
local ID_DIFF    = ID("git.action.diff")
local ID_BLAME   = ID("git.action.blame")
local ID_IGNORE  = ID("git.action.ignore")
local ID_UNIGNORE= ID("git.action.unignore")

local ID_CHECKLISTBOX      = ID("git.checklistbox")
local ID_COMBOBOX          = ID("git.combobox")
local ID_TEXTCTRL          = ID("git.textctrl")
local ID_DIFFCTRL          = ID("git.diffctrl")

local ID_LISTCONTROL=ID("git.listctrl")

--============================================================
-- utility functions for debug, functional not needed
--============================================================

local vis=utils.vis
local QW=utils.QW
local vist=utils.vist
local spairs=utils.spairs
local printf=utils.printf
local save_file=utils.save_file

printf("DIRSEP=%q\n",DIRSEP)


--
-- prepare for internal diff view
--
local fontCourier=wx.wxFont(9,wx.wxFONTFAMILY_MODERN,wx.wxFONTSTYLE_NORMAL,wx.wxFONTWEIGHT_NORMAL,
	false,"Courier New",wx.wxFONTENCODING_DEFAULT)
wx.wxDARK_GREEN=wx.wxColour(0,128,0);
wx.wxDARK_RED=wx.wxColour(128,0,0);


function GIT_PLUGIN:popen_command(cmd)
	local fd=assert(io.popen(cmd.." 2>&1 "..echostatus))
	local output=fd:read("*all")
	fd:close()
	local sts
	output=output:gsub("%s*%d+%s*$",function(n) sts=tonumber(n) return ""end)
	return output,sts
end
------------------------------------------------------------
-- the OneAndOnly command execute to capture output
------------------------------------------------------------
function GIT_PLUGIN:do_command(cmd,showoutput)
	self:SetStatus("Execute %.80s",cmd)
	if verbose>=1 then
		printf("GIT_PLUGIN:execute[[%s]]\n",cmd)
	end
	local t0=gettime()
	wx.wxBeginBusyCursor()
	local output,sts=self:popen_command(cmd)
	wx.wxEndBusyCursor()
	local t1=gettime()
	if showoutput then
		if output~="" then DisplayOutputLn(output) end
	end
	if sts~=0 then
		local msg=sprintf("Execution of\n%s\nfailed!\nStatus=%s\nOutput=%s",cmd,vis(sts),vis(output))
		wx.wxMessageBox(msg,"Git",wx.wxOK+wx.wxCANCEL+wx.wxICON_ERROR)
	end
	if verbose>=1 then
		printf("GIT_PLUGIN:sts=%s in %.3f sec\n",vis(sts),t1-t0)
		printf("GIT_PLUGIN:output=%s\n",vis(output,80))
	end
	self:SetStatus("Did %.80s",cmd)
	return output,sts
end

local function git_command(directory,args)
	return "git -C "..quoteshell(directory).." "..args
end

function GIT_PLUGIN:git_set_ignore(files,remove)
	for _,filename in ipairs(files) do
		filename=filename:gsub("\\","/"):gsub("/+$","")
		local dir,name=filename:match("^(.*)/([^/]+)$")
		if not dir then dir,name=".",filename end
		local ignorefile=(dir=="." and ".gitignore" or dir.."/.gitignore")
		local contents=""
		local full_ignorefile=self:FixPath(ignorefile)
		if wx.wxFileName(full_ignorefile):FileExists() then
			local fd=assert(io.open(full_ignorefile,"rb"))
			contents=fd:read("*all")
			fd:close()
		end
		local lines={}
		local found=false
		for line in contents:gmatch("[^\r\n]+") do
			if line==name then
				found=true
				if not remove then push(lines,line) end
			else
				push(lines,line)
			end
		end
		if not remove and not found then push(lines,name) end
		local output=#lines>0 and join(lines,"\n").."\n" or ""
		save_file(full_ignorefile,output)
	end
end

function GIT_PLUGIN:GetGitLog()
	local comments=self.GitLogComments
	if comments==nil then
		comments={}
		local output,sts=self:popen_command(git_command(self.WorkingDir,"log -20 --format=%s"))
		if sts==0 then
			for line in output:gmatch("[^\r\n]+") do
				push(comments,line)
			end
		end
		self.GitLogComments=comments
	end
	return comments
end

function GIT_PLUGIN:FixPath(filename)
	local fn=wx.wxFileName(filename)
	fn:Normalize(wx.wxPATH_NORM_ALL,self.WorkingDir)
	return fn:GetFullPath()
end

--============================================================
-- Status data
-- name    = name of status (== name of status png)
-- allowed = list of allowed actions on this status
-- show    = initial state of show control
--============================================================
local GIT_STATUS=
{
	{name="normal",		allowed=QW"delete blame",show=false},
	{name="modified",	allowed=QW"commit revert diff blame"},
	{name="conflicted",	allowed=QW"resolve diff"},
	{name="added",		allowed=QW"commit revert diff"},
	{name="deleted",	allowed=QW"commit revert"},
	{name="unversioned",allowed=QW"add delete ignore"},
	{name="ignored",	allowed=QW"delete unignore",show=false},
}
-- make the hash tables by name
for i,s in ipairs(GIT_STATUS) do GIT_STATUS[s.name]=s end


local GIT_ACTION=
{
	{name="refresh",enable=true}, -- this is always enabled
	{name="update",enable=true}, -- this is always enabled
	{name="push",enable=true}, -- this is always enabled
	{name="info",enable=true}, -- this is always enabled
	{}, -- separator
	{name="commit"},
	{name="revert"},
	{name="resolve"},
	{}, -- separator
	{name="add"},
	{name="delete"},
	{name="ignore"},
	{name="unignore"},
	{}, -- separator
	{name="diff"},
	{name="blame"},
}
for i,action in ipairs(GIT_ACTION) do if action.name then GIT_ACTION[action.name]=action end end


--============================================================
-- image handling
--============================================================

local function is_file(file)
	if wx.wxFileName(file):FileExists() then return file end
end

--
-- Get possible icon from .zbstudio/packages/Git/PNGs
--
local imgSize = wx.wxSize(16,16)
local function my_getBitmap(name)
	--printf("my_getBitmap(%s)\n",name)
	local png_file=is_file(sourcedir:gsub("\\","/").."/PNGs/"..name..".png")
	if png_file then
		-- DisplayOutputLn("PNG_FILE=",png_file)
		return wx.wxBitmap(png_file)
	end
	printf("git: no .png for %q\n",name)
	return wx.wxArtProvider.GetBitmap(name,"OTHER",imgSize)
end

local function CreateImageList(prefix)
	--
	-- create the image list
	--
	local img_w,img_h=imgSize:GetWidth(),imgSize:GetHeight()
	--DisplayOutputLn("img_w=",img_w,"img_h=",img_h)
	local imageList = wx.wxImageList(img_w,img_h);
	for i,data in ipairs(GIT_STATUS) do
		local bmp=my_getBitmap(prefix.."-"..data.name)
		data.bmpId=imageList:Add(bmp) -- 1 = add
		bmp:delete()
	end
	return imageList
end

function GIT_PLUGIN:SetStatus(...)
	ide:SetStatus(sprintf(...))
end




function GIT_PLUGIN:CreateMenuFor(enables)

	local menu = wx.wxMenu {
		--{ ID_REFRESH,TR("Refresh") },
		{ ID_UPDATE,TR("Pull") },
		{ ID_PUSH,TR("Push") },
		{ },-- separator
		{ ID_COMMIT,TR("Commit") },
		{ ID_REVERT,TR("Revert") },
		{ },-- separator
		{ ID_RESOLVE,TR("Resolve") },
		{ },-- separator
		{ ID_ADD,TR("Add") },
		{ ID_DELETE,TR("Delete") },
		{ ID_IGNORE,TR("Ignore") },
		{ ID_UNIGNORE,TR("Unignore") },
		{ },-- separator
		{ ID_DIFF,TR("Git Diff") },
		{ ID_BLAME,TR("Git Blame") },
	}

	-- enable menu entry according to git state
	menu:Enable(ID_COMMIT,enables.commit ==true)
	menu:Enable(ID_REVERT,enables.revert ==true)
	menu:Enable(ID_RESOLVE,enables.resolve==true)
	menu:Enable(ID_ADD,enables.add    ==true)
	menu:Enable(ID_DELETE,enables.delete ==true)
	menu:Enable(ID_DIFF,enables.diff   ==true)
	menu:Enable(ID_IGNORE,enables.ignore ==true)
	menu:Enable(ID_UNIGNORE,enables.unignore ==true)
	menu:Enable(ID_BLAME,enables.blame   ==true)
	return menu
end

--
-- render output of diff to a text control
--
local function DiffOutputToTextCtrl(ctrl,output)
	ctrl:Clear()
	local block,have_color
	for line in output:gmatch("[^\r\n]+") do
		local want_color=wx.wxBLACK
		if line:match("^%+") then
			want_color=wx.wxDARK_GREEN
		elseif line:match("^%-") then
			want_color=wx.wxDARK_RED
		end
		if have_color~=want_color then
			if block then
				ctrl:AppendText(block)
				block=nil
			end
			ctrl:SetDefaultStyle(wx.wxTextAttr(want_color))
			have_color=want_color
		end
		block=(block or "")..line.."\n"
	end
	if block then
		ctrl:AppendText(block)
	end
end


function GIT_PLUGIN:CreateDialog(Caption,action,FileList,comment_needed,diffallowed)
	printf("GIT_PLUGIN:CreateDialog(%s,%s,%s,%s,%s)\n",vis(Caption),vis(action),vist(FileList),vis(comment_needed),vis(diffallowed))
	if type(FileList)=="string" then FileList={FileList}end
	if #FileList==0 then return end

	local frame = self.parent
	--
	-- the dialog with a sizer
	--
	local dialog = wx.wxDialog(frame,wx.wxID_ANY,Caption,
		wx.wxDefaultPosition,wx.wxDefaultSize,
		wx.wxDEFAULT_DIALOG_STYLE+wx.wxRESIZE_BORDER)
	local mainSizer = wx.wxBoxSizer(wx.wxVERTICAL)

	--
	-- the text input area
	--
	local textCtrl,comboBox

	if comment_needed then  -- some actions do not need a comment e.g. resolve/revert

		textCtrl = wx.wxTextCtrl(dialog,ID_TEXTCTRL,"-please-enter-comment-",
			wx.wxDefaultPosition,wx.wxSize(600,120),
			wx.wxTE_MULTILINE+wx.wxTE_DONTWRAP)

		local comboContent = GIT_PLUGIN:GetGitLog()

		comboBox = wx.wxComboBox(dialog,ID_COMBOBOX,TR("Select last recent comment"),
			wx.wxDefaultPosition,wx.wxDefaultSize,
			comboContent,
			wx.wxTE_PROCESS_ENTER)

		mainSizer:Add(textCtrl,0,wx.wxEXPAND+wx.wxALL,5)
		mainSizer:Add(comboBox,0,wx.wxEXPAND+wx.wxALL,5)
	end

	--
	-- the checklist box
	--
	local base=0
	if #FileList>1 then
		table.insert(FileList,1,"*ALL*")
		base=1
	end
	local checkListBox=wx.wxCheckListBox(dialog,ID_CHECKLISTBOX,wx.wxDefaultPosition,wx.wxDefaultSize,FileList)
	for i=0,#FileList-1 do
		checkListBox:Check(i,true)
	end
	mainSizer:Add(checkListBox,0,wx.wxEXPAND+wx.wxALL,5)
	--
	-- the diff control
	--
	local diffCtrl=nil
	if diffallowed then
		diffCtrl=wx.wxTextCtrl(dialog,ID_DIFFCTRL,"...DIFF...",
			wx.wxDefaultPosition,wx.wxSize(800,600),
			wx.wxTE_MULTILINE+wx.wxTE_DONTWRAP+wx.wxTE_RICH+wx.wxTE_READONLY)
		diffCtrl:SetFont(fontCourier)
		mainSizer:Add(diffCtrl,1,wx.wxEXPAND+wx.wxALL,5)
	end

	local buttonSizer = wx.wxBoxSizer( wx.wxHORIZONTAL )

	local okButton = wx.wxButton(dialog,wx.wxID_OK,"Ok") -- NEED this for validators to work
	okButton:Enable(false)
	okButton:SetDefault()

	local cancelButton = wx.wxButton(dialog,wx.wxID_CANCEL,"Cancel")


	buttonSizer:Add( okButton,0,wx.wxALIGN_CENTER+wx.wxALL,5 )
	buttonSizer:Add( cancelButton,0,wx.wxALIGN_CENTER+wx.wxALL,5 )

	mainSizer:Add(   buttonSizer,0,wx.wxALIGN_CENTER+wx.wxALL,5 )

	dialog:SetSizer(mainSizer)
	mainSizer:SetSizeHints(dialog)

	local function HandleComboBoxSelected(event)
		textCtrl:ChangeValue(event:GetString()) -- set comment according to selected combo box item
	end

	local function HandleCheckBoxSelected(event)
		local check_box_text = event:GetString()
		if check_box_text=="*ALL*" then
			local on=checkListBox:IsChecked(0)
			for i=base,#FileList-1 do
				checkListBox:Check(i,on)
			end
		elseif diffCtrl then
			local cmd=git_command(self.WorkingDir,"diff HEAD -- "..quoteshell(self:FixPath(check_box_text)))
			local output,sts=self:do_command(cmd)
			DiffOutputToTextCtrl(diffCtrl,output)
		end

		local anyChecked=false;
		for i=base,#FileList-1 do
			if checkListBox:IsChecked(i) then
				anyChecked=true
				break
			end
		end
		okButton:Enable(anyChecked)
	end

	-- connect selection of combo box to function
	dialog:Connect(ID_COMBOBOX,wx.wxEVT_COMMAND_COMBOBOX_SELECTED,HandleComboBoxSelected)
	-- connect selcetion of combo box to function
	dialog:Connect(ID_CHECKLISTBOX,wx.wxEVT_COMMAND_CHECKLISTBOX_TOGGLED,HandleCheckBoxSelected)
	dialog:Connect(ID_CHECKLISTBOX,wx.wxEVT_COMMAND_LISTBOX_SELECTED,HandleCheckBoxSelected)

	local result = dialog:ShowModal()

	if result == wx.wxID_OK then

		if action=="resolve" then action="add" end

		local selected_filenames_list={}
		for i=base,#FileList-1 do
			if checkListBox:IsChecked(i) then
				local filename=self:FixPath(checkListBox:GetString(i))
				push(selected_filenames_list,quoteshell(filename))
			end
		end
		local selected_filenames_str=table.concat(selected_filenames_list," ")

		local commands={}
		if textCtrl then
			local comment=textCtrl:GetValue():gsub("^%s+",""):gsub("%s+$","")
			printf("comment is %s\n",vis(comment))
			push(commands,git_command(self.WorkingDir,
				action..' -m '..quoteshell(comment)..' -- '..selected_filenames_str))
			push(self.GitLogComments,comment)
		elseif action=="revert" then
			local staged_additions,other_changes={},{}
			for i=base,#FileList-1 do
				if checkListBox:IsChecked(i) then
					local filename=self:FixPath(checkListBox:GetString(i))
					local entry=self.gitStatusEntries[checkListBox:GetString(i)]
					push(entry and entry.status=="added" and staged_additions or other_changes,
						quoteshell(filename))
				end
			end
			if #staged_additions>0 then
				push(commands,git_command(self.WorkingDir,
					"rm -f --cached -- "..table.concat(staged_additions," ")))
			end
			if #other_changes>0 then
				push(commands,git_command(self.WorkingDir,
					"restore --source=HEAD --staged --worktree -- "..table.concat(other_changes," ")))
			end
		else
			push(commands,git_command(self.WorkingDir,action..' -- '..selected_filenames_str))
		end
		for _,cmd in ipairs(commands) do
			printf("cmd=[[%s]]\n",cmd)
			local _,sts=self:do_command(cmd,true)
			if sts~=0 then break end
		end
		self:UpdateGitStatus()
	end
	dialog:Destroy()

end


function GIT_PLUGIN:ShowDiffOutputWindow(Caption,DiffOutput)

	local frame = self.parent
	-- the dialog
	local dialog = wx.wxDialog(frame,wx.wxID_ANY,Caption,
		wx.wxDefaultPosition,wx.wxDefaultSize,
		wx.wxDEFAULT_DIALOG_STYLE+wx.wxRESIZE_BORDER)
	-- the sizer
	local mainSizer = wx.wxBoxSizer(wx.wxVERTICAL)

	local diffText=wx.wxTextCtrl(dialog,wx.wxID_ANY,"",
		wx.wxDefaultPosition,wx.wxSize(800,600),
		wx.wxTE_MULTILINE+wx.wxTE_DONTWRAP+wx.wxTE_RICH)
	diffText:SetFont(fontCourier)
	mainSizer:Add(diffText,1,wx.wxEXPAND+wx.wxALL,5)


	local okButton=wx.wxButton(dialog,wx.wxID_OK,"Close") -- NEED this for validators to work
	okButton:SetDefault()
	local buttonSizer = wx.wxBoxSizer( wx.wxHORIZONTAL )

	buttonSizer:Add(okButton,0,wx.wxALIGN_CENTER+wx.wxALL,5 )
	mainSizer:Add(buttonSizer,0,wx.wxALIGN_CENTER+wx.wxALL,5 )

	dialog:SetSizer(mainSizer)
	mainSizer:SetSizeHints(dialog)

	DiffOutputToTextCtrl(diffText,DiffOutput)
	local result = dialog:ShowModal()
	dialog:Destroy()
end


function GIT_PLUGIN:DoAskAction(title,action,filenames)
	if filenames and #filenames>0 then
		local msg=title.." "..join(filenames,"\n").."?"
		for f=1,#filenames do
			filenames[f]=self:FixPath(filenames[f])
		end

		local cmd=git_command(self.WorkingDir,action.." -- "..quoteshell(filenames))
		local btn=wx.wxMessageBox(msg.."\n\n("..cmd..")","Git",wx.wxOK+wx.wxCANCEL+wx.wxICON_QUESTION)
		if btn==wx.wxOK then
			self:do_command(cmd,true)
			self:UpdateGitStatus()
		end
	end
end

function GIT_PLUGIN:DoAskUpdate(filenames)
	if not self.WorkingDir or not self.isGitDir then
		wx.wxMessageBox("Open a Git project before pulling changes.","Git",wx.wxOK+wx.wxICON_ERROR)
		return
	end
	local cmd=git_command(self.WorkingDir,"pull")
	local btn=wx.wxMessageBox("Pull changes from the configured upstream branch?\n\n("..cmd..")","Git",wx.wxOK+wx.wxCANCEL+wx.wxICON_QUESTION)
	if btn==wx.wxOK then
		self:do_command(cmd,true)
		self:UpdateGitStatus()
	end
end

function GIT_PLUGIN:DoAskPush()
	if not self.WorkingDir or not self.isGitDir then
		wx.wxMessageBox("Open a Git project before pushing commits.","Git",wx.wxOK+wx.wxICON_ERROR)
		return
	end
	local cmd=git_command(self.WorkingDir,"push")
	local btn=wx.wxMessageBox("Push commits to the configured upstream branch?\n\n("..cmd..")","Git",wx.wxOK+wx.wxCANCEL+wx.wxICON_QUESTION)
	if btn==wx.wxOK then
		self:do_command(cmd,true)
		self:UpdateGitStatus()
	end
end

function GIT_PLUGIN:DoAskAdd(filenames)
	return self:DoAskAction("Add files","add",filenames)
end

function GIT_PLUGIN:DoAskDelete(filenames)
	if not filenames or #filenames==0 then return end
	local tracked,untracked,ignored={},{},{}
	for _,filename in ipairs(filenames) do
		local entry=self.gitStatusEntries[filename]
		if entry and entry.status=="unversioned" then
			push(untracked,self:FixPath(filename))
		elseif entry and entry.status=="ignored" then
			push(ignored,self:FixPath(filename))
		else
			push(tracked,self:FixPath(filename))
		end
	end
	local commands={}
	if #tracked>0 then push(commands,git_command(self.WorkingDir,"rm -f -- "..quoteshell(tracked))) end
	if #untracked>0 then push(commands,git_command(self.WorkingDir,"clean -f -d -- "..quoteshell(untracked))) end
	if #ignored>0 then push(commands,git_command(self.WorkingDir,"clean -f -d -X -- "..quoteshell(ignored))) end
	local details={}
	for _,cmd in ipairs(commands) do push(details,cmd) end
	local btn=wx.wxMessageBox("Delete files "..join(filenames,"\n").."?\n\n"..join(details,"\n"),"Git",wx.wxOK+wx.wxCANCEL+wx.wxICON_QUESTION)
	if btn==wx.wxOK then
		for _,cmd in ipairs(commands) do
			local _,sts=self:do_command(cmd,true)
			if sts~=0 then break end
		end
		self:UpdateGitStatus()
	end
end

function GIT_PLUGIN:DoShowDiff(filename)
	if filename then
		if path_to_diff_tool then
			local qname=quoteshell(self:FixPath(filename))
			local cmd=path_to_diff_tool.." "..qname
			if path_to_diff_tool:match("{{path}}") then
				cmd=path_to_diff_tool:gsub("{{path}}",qname)
			end
			printf("cmd=[[%s]]\n",cmd)
			os.execute(cmd.." &")
		else
			local cmd=git_command(self.WorkingDir,"diff HEAD -- "..quoteshell(self:FixPath(filename)))
			local output,sts=self:do_command(cmd)
			self:ShowDiffOutputWindow(filename,output)
		end
	end
end

function GIT_PLUGIN:DoShowBlame(filename)
	if filename then
		local cmd=git_command(self.WorkingDir,"blame -- "..quoteshell(self:FixPath(filename)))
		local output,sts=self:do_command(cmd)
		self:ShowDiffOutputWindow(filename,output)
	end
end

function GIT_PLUGIN:DoOnIgnore(filenames,remove)
	utils.ShowData("ignore.filenames",filenames)
	for f=1,#filenames do
			filenames[f]=self:FixPath(filenames[f]):gsub("\\","/")
	end
	utils.ShowData("ignore.filenames",filenames)

	local directories=setmetatable({},mt_autocreate)
	for _,filename in ipairs(filenames) do
		local dir,name=filename:match("^(.+)/(.+)$")
		if not dir then dir='.' name=filename end
		if dir then
			push(directories[dir].filenames,name)
			local ext=filename:match("%.%w+$")
			if ext then
				add(directories[dir].exts,"*"..ext)
			end
		end
	end
	utils.ShowData("ignore.directories",directories)
	local arguments={}
	local menuEntries={}
	local function add_ignore(dir,args)
		if args and #args>0 then
			local n=#arguments+1
			local msg=sprintf("in %s ignore %s",dir,join(args," "))
			menuEntries[n]={n,msg}
			arguments[n]={dir=dir,args=args}
		end
	end

	for directory,data in spairs(directories) do
		add_ignore(directory,data.filenames)
		add_ignore(directory,data.exts)
	end
	utils.ShowData("ignore.arguments",arguments)
	utils.ShowData("ignore.menuEntries",menuEntries)

	local menu = wx.wxMenu(menuEntries)
	local selected_arguments
	menu:Connect(wx.wxID_ANY,wx.wxEVT_COMMAND_MENU_SELECTED,function(event)
			selected_arguments=arguments[event:GetId()]
		end)
	self.gitListCtrl:PopupMenu(menu)
	if selected_arguments then
		local args={}
		for a,arg in ipairs(selected_arguments.args) do
			push(args,selected_arguments.dir.."/"..arg)
		end

		local btn=wx.wxMessageBox("git ignore "..quoteshell(args),"Git",wx.wxOK+wx.wxCANCEL+wx.wxICON_QUESTION)
		if btn==wx.wxOK then
			self:git_set_ignore(args,remove)
			self:UpdateGitStatus()
		end
	end
end

function GIT_PLUGIN:GetSelectedListItems()
	local filenames={}
	local itemId=self.gitListCtrl:GetNextItem(-1,wx.wxLIST_NEXT_ALL,wx.wxLIST_STATE_SELECTED)
	while itemId>=0 do
		local itemData=self.gitListCtrl:GetItemData(itemId)
		local entry=self.gitStatusEntries[itemData]
		push(filenames,entry.path)
		itemId=self.gitListCtrl:GetNextItem(itemId,wx.wxLIST_NEXT_ALL,wx.wxLIST_STATE_SELECTED)
	end
	return filenames
end


function GIT_PLUGIN:GetSelectedListItemsForAction(action)
	local filenames={}
	local itemId=self.gitListCtrl:GetNextItem(-1,wx.wxLIST_NEXT_ALL,wx.wxLIST_STATE_SELECTED)
	while itemId>=0 do
		local itemData=self.gitListCtrl:GetItemData(itemId)
		local entry=self.gitStatusEntries[itemData]
		local status=entry.status
		local status_allowed=GIT_STATUS[status] and GIT_STATUS[status].allowed
		if status_allowed and status_allowed[action] then
			push(filenames,entry.path)
		end
		itemId=self.gitListCtrl:GetNextItem(itemId,wx.wxLIST_NEXT_ALL,wx.wxLIST_STATE_SELECTED)
	end
	return filenames
end



function GIT_PLUGIN:OnListCtrlRightClick(event) -- create menu items on git file tree
	if not self.isGitDir then return end
	printf("git: OnListCtrlRightClick(%s)\n",vis(event))
	local selected=self:GetSelectedListItems()
	if #selected==0 then return end
	local enables=self:GetEnablesForFiles(selected)
	local menu = self:CreateMenuFor(enables)
	self.gitListCtrl:PopupMenu(menu)
end


--============================================================
-- this is the main function to create and populate the
-- Git panel "Pending changes"
--============================================================

function GIT_PLUGIN:CreateGitPanel(parent)

	self.parent=parent
	--
	-- create panel
	--
	local gitPanel = wx.wxPanel(parent, wx.wxID_ANY)

	--
	-- vertical sizer to put elements
	--
	local vSizer = wx.wxBoxSizer(wx.wxVERTICAL)

	-------------------------------------------------------------------------
	-- Create the action toggle toolbar
	-------------------------------------------------------------------------




	GIT_ACTION.refresh.onClick=function(event)
		self:UpdateGitStatus()
	end

	GIT_ACTION.update.onClick=function(event)
		self:DoAskUpdate(GIT_PLUGIN:GetSelectedListItemsForAction("update"))
	end

	GIT_ACTION.push.onClick=function(event)
		self:DoAskPush()
	end

	GIT_ACTION.add.onClick=function(event)
		self:DoAskAdd(GIT_PLUGIN:GetSelectedListItemsForAction("add"))
	end

	GIT_ACTION.delete.onClick=function(event)
		self:DoAskDelete(GIT_PLUGIN:GetSelectedListItemsForAction("delete"))
	end

	GIT_ACTION.diff.onClick=function(event)
		local filenames=GIT_PLUGIN:GetSelectedListItemsForAction("diff")
		if #filenames==1 then
			self:DoShowDiff(filenames[1])
		end
	end

	GIT_ACTION.blame.onClick=function(event)
		local filenames=GIT_PLUGIN:GetSelectedListItemsForAction("blame")
		if #filenames==1 then
			self:DoShowBlame(filenames[1])
		end
	end

	GIT_ACTION.info.onClick=function(event)

		-- create the dialog frame

		local dialog=wx.wxDialog(parent,wx.wxID_ANY,TR"git info",wx.wxDefaultPosition,wx.wxDefaultSize)
		local panel = wx.wxPanel(dialog,wx.wxID_ANY)
		local mainSizer = wx.wxBoxSizer(wx.wxVERTICAL)
		local flexGridSizer=wx.wxFlexGridSizer(0,2,0,0)


		local function AddInfo(name,value)
			local staticText=wx.wxStaticText(panel,wx.wxID_ANY,name)
			local textCtrl=wx.wxStaticText(panel,wx.wxID_ANY,value)
			flexGridSizer:Add( staticText,0,wx.wxALIGN_CENTER_VERTICAL+wx.wxALL,1)
			flexGridSizer:Add( textCtrl,0,wx.wxGROW+wx.wxALIGN_LEFT+wx.wxALL,1)
		end


		local function GitValue(args)
			local value,sts=self:popen_command(git_command(self.WorkingDir,args))
			if sts==0 then return value:gsub("%s+$","") end
		end
		local branch=GitValue("branch --show-current")
		AddInfo("Path",GitValue("rev-parse --show-toplevel") or self.WorkingDir)
		AddInfo("Branch",branch and branch~="" and branch or "detached HEAD")
		AddInfo("Commit",GitValue("log -1 --format="..quoteshell("%h %an <%ae> %s")) or "No commits yet")
		local remote=GitValue("remote get-url origin")
		if remote then AddInfo("Remote",remote) end
		--dialog:CreateButtonSizer(wx.wxID_CLOSE)
		local buttonSizer = wx.wxBoxSizer( wx.wxHORIZONTAL )
		local closeButton = wx.wxButton( panel,wx.wxID_OK, "Close")



		mainSizer:Add(      flexGridSizer, 1, wx.wxGROW+wx.wxALIGN_CENTER+wx.wxALL, 5 )


		buttonSizer:Add( closeButton, 0, wx.wxALIGN_CENTER+wx.wxALL, 5 )
		mainSizer:Add(    buttonSizer, 0, wx.wxALIGN_CENTER+wx.wxALL, 5 )



		panel:SetSizer( mainSizer )
		mainSizer:SetSizeHints(dialog )
		dialog:ShowModal()
	end




	GIT_ACTION.ignore.onClick=function(event)
		local filenames=GIT_PLUGIN:GetSelectedListItemsForAction("ignore")
		self:DoOnIgnore(filenames)
	end

	GIT_ACTION.unignore.onClick=function(event)
		local filenames=GIT_PLUGIN:GetSelectedListItemsForAction("unignore")
		self:DoOnIgnore(filenames,true)
	end

	GIT_ACTION.commit.onClick=function(event)
		self:CreateDialog("Commit","commit",GIT_PLUGIN:GetSelectedListItemsForAction("commit"),true,true)
		self.GitLogComments=nil
	end

	GIT_ACTION.resolve.onClick=function(event)
		self:CreateDialog("Resolve","resolve",GIT_PLUGIN:GetSelectedListItemsForAction("resolve"),false,true)
	end

	GIT_ACTION.revert.onClick=function(event)
		self:CreateDialog("Revert","revert",GIT_PLUGIN:GetSelectedListItemsForAction("revert"),false,true)
	end

	-------------------------------------------------------------------------
	-- Create the action toggle toolbar
	-------------------------------------------------------------------------
	local gitActionShowToolBar = wx.wxToolBar(gitPanel,wx.wxID_ANY,wx.wxDefaultPosition,wx.wxDefaultSize,wx.wxNO_BORDER + wx.wxTB_FLAT)
	self.gitActionShowToolBar=gitActionShowToolBar
	for i,data in ipairs(GIT_ACTION) do
		if data.name then
			local bmp=my_getBitmap("action-"..data.name)
			local toolId=NewID()
			local label=data.name=="update" and "Pull" or data.name=="push" and "Push" or data.name
			gitActionShowToolBar:AddTool(toolId,label,bmp,label.." items")
			if data.onClick then
				gitActionShowToolBar:Connect(toolId,wx.wxEVT_COMMAND_TOOL_CLICKED,data.onClick)
			end
			data.actionToolId=toolId
			bmp:delete()
		else
			gitActionShowToolBar:AddSeparator()
		end
	end

	gitActionShowToolBar:AddSeparator()
	gitActionShowToolBar:AddSeparator()

	local function OnToggle(event,status)
		local toolId=event:GetId()
		local show=gitActionShowToolBar:GetToolState(toolId)
		status.show=show
		GIT_PLUGIN:Step3aUpdateGitListControl()
		GIT_PLUGIN:Step3bUpdateActionToolbar()
	end


	--
	-- add the "show" toggles to the toolbar
	--
	for i,data in ipairs(GIT_STATUS) do
		local show=data.show if show==nil then show=true end
		data.show=show
		local bmp=my_getBitmap("status-"..data.name)
		local toolId=NewID()
		data.statusToolId=toolId
		gitActionShowToolBar:AddTool(toolId,data.name,bmp,"show "..data.name.." items",wx.wxITEM_CHECK )
		gitActionShowToolBar:ToggleTool(toolId,show)
		gitActionShowToolBar:SetToolClientData(toolId,wx.wxObject(data))
		bmp:delete()
		gitActionShowToolBar:Connect(toolId,wx.wxEVT_COMMAND_TOOL_CLICKED,function(event) OnToggle(event,data)end)
	end

	--
	-- required,else icons wont show
	--
	gitActionShowToolBar:Realize()


	local gitListCtrl = wx.wxListCtrl(gitPanel,ID_LISTCONTROL,wx.wxDefaultPosition,wx.wxDefaultSize,
		wx.wxLC_ALIGN_LEFT+	wx.wxLC_REPORT)


	gitListCtrl:Connect(ID_LISTCONTROL,wx.wxEVT_COMMAND_LIST_ITEM_SELECTED,function()
			GIT_PLUGIN:Step3bUpdateActionToolbar()
		end)

	gitListCtrl:Connect(ID_LISTCONTROL,wx.wxEVT_COMMAND_LIST_ITEM_DESELECTED,function()
			GIT_PLUGIN:Step3bUpdateActionToolbar()
		end)

	gitListCtrl:Connect(ID_LISTCONTROL,wx.wxEVT_COMMAND_LIST_ITEM_RIGHT_CLICK,function(event)
			GIT_PLUGIN:OnListCtrlRightClick(event)
		end)

	gitListCtrl:Connect(ID_LISTCONTROL,wx.wxEVT_COMMAND_LIST_ITEM_ACTIVATED,function(event)
			GIT_PLUGIN:OnActivate(event)
		end)



	local gitImageList=CreateImageList("status")
	gitListCtrl:AssignImageList(gitImageList,wx.wxIMAGE_LIST_SMALL)
	gitListCtrl:InsertColumn(0,"Status")
	gitListCtrl:InsertColumn(1,"Path")

	vSizer:Add(gitActionShowToolBar, 0, wx.wxALL + wx.wxGROW , 2)
	vSizer:Add(gitListCtrl, 1, wx.wxALL + wx.wxGROW, 2)
	gitPanel:SetSizer(vSizer)
	vSizer:SetSizeHints(gitPanel)
	self.gitListCtrl=gitListCtrl


	gitListCtrl:Connect(ID_REFRESH,	wx.wxEVT_COMMAND_MENU_SELECTED,GIT_ACTION.refresh.onClick)
	gitListCtrl:Connect(ID_UPDATE,	wx.wxEVT_COMMAND_MENU_SELECTED,GIT_ACTION.update.onClick)
	gitListCtrl:Connect(ID_PUSH,	wx.wxEVT_COMMAND_MENU_SELECTED,GIT_ACTION.push.onClick)
	gitListCtrl:Connect(ID_COMMIT,	wx.wxEVT_COMMAND_MENU_SELECTED,GIT_ACTION.commit.onClick)
	gitListCtrl:Connect(ID_REVERT,	wx.wxEVT_COMMAND_MENU_SELECTED,GIT_ACTION.revert.onClick)
	gitListCtrl:Connect(ID_ADD,     wx.wxEVT_COMMAND_MENU_SELECTED,GIT_ACTION.add.onClick)
	gitListCtrl:Connect(ID_DELETE,	wx.wxEVT_COMMAND_MENU_SELECTED,GIT_ACTION.delete.onClick)
	gitListCtrl:Connect(ID_RESOLVE, wx.wxEVT_COMMAND_MENU_SELECTED,GIT_ACTION.resolve.onClick)
	gitListCtrl:Connect(ID_DIFF,	wx.wxEVT_COMMAND_MENU_SELECTED,GIT_ACTION.diff.onClick)
	gitListCtrl:Connect(ID_BLAME,	wx.wxEVT_COMMAND_MENU_SELECTED,GIT_ACTION.blame.onClick)
	gitListCtrl:Connect(ID_IGNORE,  wx.wxEVT_COMMAND_MENU_SELECTED,GIT_ACTION.ignore.onClick)
	gitListCtrl:Connect(ID_UNIGNORE,wx.wxEVT_COMMAND_MENU_SELECTED,GIT_ACTION.unignore.onClick)

	return gitPanel
end

function GIT_PLUGIN:OnActivate(event)
	local itemId = event:GetIndex()
	if verbose>=2 then printf("GIT_PLUGIN:OnActivate() itemId=%s\n",vist(itemId)) end
	local itemData=self.gitListCtrl:GetItemData(itemId)
	if verbose>=2 then printf("GIT_PLUGIN:OnActivate() itemData=%s\n",vist(itemData))end
	local entry=self.gitStatusEntries[itemData]
	if verbose>=2 then printf("GIT_PLUGIN:OnActivate() entry=%s\n",vist(entry))end
	LoadFile(entry.full_path,nil,true)
end

--
-- Create the Git Tab
--
function GIT_PLUGIN:CreateGitTab()

	local t1 = gettime()
	--
	-- assign an image list to the toolbar
	--
	ide.filetree.projtreeCtrl:AssignStateImageList(CreateImageList("status"))

	local gitPanel=GIT_PLUGIN:CreateGitPanel(ide.frame)

	--
	-- add panel according to layout
	--
	local function reconfigure(pane)
		pane:TopDockable(false)
		:BottomDockable(false)
		:MinSize(150,-1)
		:BestSize(300,-1)
		:FloatingSize(200,300)
	end

	-- get the git panel
	local layout = ide:GetSetting("/view", "uimgrlayout")
	--
	-- add a panel to the Project Notebook
	--
	if not layout or not layout:find("gitpanel") then
		self.panel=ide:AddPanelDocked(ide:GetOutputNotebook(), gitPanel, "gitpanel", TR("GIT Pending Changes"), reconfigure, false)
	else
		--self.panel=ide:AddPanel(gitTreeCtrl, "gitpanel", TR("Pending Changes"), reconfigure)
	end

end
--]]
local function is_git_dir(path)
	local output,sts=GIT_PLUGIN:popen_command(git_command(path,"rev-parse --show-toplevel"))
	if sts==0 then return output:gsub("%s+$","") end
end




--============================================================
-- git processing steps
--============================================================

------------------------------------------------------------
-- read git status and save parsed output
------------------------------------------------------------
function GIT_PLUGIN:Step1ReadGitStatus()
	self.git_status=nil
	if self.WorkingDir then
		local t0=gettime()
		local output,sts=self:do_command(git_command(self.WorkingDir,
			"status --porcelain=v1 -z --ignored --untracked-files=all"))
		if sts==0 then self.git_status=output end
		local t1=gettime()
		if verbose>=2 then printf("GIT_PLUGIN:git status %.3f sec\n",t1-t0) end
	end
end

function GIT_PLUGIN:Step2ParseGitStatus()
	local gitStatusEntries={}
	local function split_null_terminated(output)
		local paths,pos={},1
		while pos<=#output do
			local stop=output:find("\0",pos,true)
			if not stop then break end
			if stop>pos then push(paths,output:sub(pos,stop-1)) end
			pos=stop+1
		end
		return paths
	end
	if self.git_status then
		local paths=split_null_terminated(self.git_status)
		local n=1
		while n<=#paths do
			local record=paths[n]
			local code=record:sub(1,2)
			local entry_path=record:sub(4)
			local status
			if code=="??" then
				status="unversioned"
			elseif code=="!!" then
				status="ignored"
			elseif code:find("U",1,true) or code=="AA" or code=="DD" then
				status="conflicted"
			elseif code:find("D",1,true) then
				status="deleted"
			elseif code:find("A",1,true) then
				status="added"
			else
				status="modified"
			end
			local moved_from
			if code:find("R",1,true) or code:find("C",1,true) then
				moved_from=paths[n+1]
				n=n+1
			end
			local data={full_path=self:FixPath(entry_path),status=status,path=entry_path,moved_from=moved_from}
			push(gitStatusEntries,data)
			gitStatusEntries[entry_path]=data
			n=n+1
		end
		local tracked,sts=self:popen_command(git_command(self.WorkingDir,"ls-files -z"))
		if sts==0 then
			for _,entry_path in ipairs(split_null_terminated(tracked)) do
				if not gitStatusEntries[entry_path] then
					local data={full_path=self:FixPath(entry_path),status="normal",path=entry_path}
					push(gitStatusEntries,data)
					gitStatusEntries[entry_path]=data
				end
			end
		end
	end
	self.gitStatusEntries=gitStatusEntries
end


------------------------------------------------------------
-- show items selected by the show status
------------------------------------------------------------
function GIT_PLUGIN:Step3aUpdateGitListControl()
	local t1=gettime()
	local gitListCtrl=self.gitListCtrl
	gitListCtrl:DeleteAllItems()
	if not self.isGitDir then
		gitListCtrl:InsertItem(1,"-no-git-dir-")
		gitListCtrl:SetColumnWidth(0,wx.wxLIST_AUTOSIZE);
		return
	end
	local cnt=0
	for i,entry in ipairs(self.gitStatusEntries) do
		local path=entry.path
		local status=entry.status
		if GIT_STATUS[status].show then
			local itemIdx=cnt cnt=cnt+1
			gitListCtrl:InsertItem(itemIdx,status,GIT_STATUS[status].bmpId)
			if entry.moved_from then
				path=sprintf("%s (moved from %s)",path,entry.moved_from)
			end
			if entry.moved_to then
				path=sprintf("%s (moved to %s)",path,entry.moved_to)
			end
			gitListCtrl:SetItem(itemIdx,1,path)
			gitListCtrl:SetItemData(itemIdx,i)
		end
	end

	-- autosize

	gitListCtrl:SetColumnWidth(0,wx.wxLIST_AUTOSIZE);
	gitListCtrl:SetColumnWidth(1,wx.wxLIST_AUTOSIZE);

	local w0=gitListCtrl:GetColumnWidth(0)
	if w0<80 then
		gitListCtrl:SetColumnWidth(0,80);
		w0=gitListCtrl:GetColumnWidth(0)
	end
	local w1=gitListCtrl:GetColumnWidth(1)
	local wlist=gitListCtrl:GetSize():GetWidth()
	if w0+w1<wlist then
		gitListCtrl:SetColumnWidth(1,wlist-w0);
	end
	local t2=gettime()
	if verbose>1 then printf("GIT_PLUGIN:Step3aUpdateGitListControl(): %.3f sec\n",t2-t1) end
end


function GIT_PLUGIN:GetEnablesForFiles(filenames)
	local enables={}
	-- default enable
	for a,action in ipairs(GIT_ACTION) do
		if action.enable then
			enables[action.name]=1
		end
	end
	-- detect which status available
	local gitStatusEntries=self.gitStatusEntries
	local have_status={}
	for f,filename in ipairs(filenames) do
		local entry=gitStatusEntries[filename]
		if entry then
			have_status[entry.status]=true
		end
	end
	for status in pairs(have_status) do
		local status_allowed=GIT_STATUS[status].allowed
		if status_allowed then
			for action in pairs(status_allowed) do
				enables[action]=true
			end
		end
	end
	return enables
end

------------------------------------------------------------
-- disable/enable action items dependent on selected entries
------------------------------------------------------------
function GIT_PLUGIN:Step3bUpdateActionToolbar()
	--
	-- if not git then
	--
	if not self.isGitDir then
		for a,action in ipairs(GIT_ACTION) do
			if action.name then
				self.gitActionShowToolBar:EnableTool(action.actionToolId,false)
			end
		end
		for s,status in ipairs(GIT_STATUS) do
			if status.name then
				self.gitActionShowToolBar:EnableTool(status.statusToolId,false)
			end
		end
		return
	end
	local filenames=self:GetSelectedListItems()
	local enables=self:GetEnablesForFiles(filenames)

	for a,action in ipairs(GIT_ACTION) do
		if action.name then
			local enable=enables[action.name] or false
			self.gitActionShowToolBar:EnableTool(action.actionToolId,enable)
		end
	end
	-- hide all
	for s,status in ipairs(GIT_STATUS) do
		if status.name then
			self.gitActionShowToolBar:EnableTool(status.statusToolId,true)
		end
	end

end


--
-- get git status and repopulate the Git tab
--
function GIT_PLUGIN:Step3cUpdateProjectTree()
	local t0=gettime()
	if not self.isGitDir then return end
	local tree=ide:GetProjectTree()
	for e,entry in ipairs(self.gitStatusEntries) do
		local item=tree:FindItem(entry.path)
		local id=GIT_STATUS[entry.status].bmpId
		if item and id then
			tree:SetItemState(item,id)
		end
	end
	local t1=gettime()
	if verbose>1 then printf("GIT_PLUGIN:Step3cUpdateProjectTree(): %.3f sec\n",t1-t0) end

end


function GIT_PLUGIN:UpdateGitStatus()
	-- if not git
	if not self.isGitDir then return end

	if verbose>=1 then print("GIT_PLUGIN:UpdateGitStatus()") end
	self.git_status=nil
	self.gitStatusEntries=nil
	self:Step1ReadGitStatus()
	self:Step2ParseGitStatus()
	self:Step3aUpdateGitListControl()
	self:Step3bUpdateActionToolbar()
	self:Step3cUpdateProjectTree()
end


local function DeleteCustomerPage(projnotebook, page_name)
	local count = projnotebook:GetPageCount()
	DisplayOutputLn("DeleteCustomerPage() : count="..count)

	if count >  1 then
		for pos = 0, count-1 do
			local gpt=projnotebook:GetPageText(pos)
			DisplayOutputLn("DeleteCustomerPage() : GetPageText("..pos..")="..gpt)
			if projnotebook:GetPageText(pos) == page_name then
				DisplayOutputLn("git: page to delete found  at position:  ",  pos)
				projnotebook:DeletePage(pos)
			end
		end
	end
end



------------------------------------------------------------
-- get items from the tree
-- return {list-of-selected},focused
------------------------------------------------------------
function GIT_PLUGIN:GetSelectedTreeItems()
	local tree=ide:GetProjectTree()
	local rootId=tree:GetRootItem()
	local rootText=tree:GetItemText(rootId)
	local function GetText(itemId)
		if itemId:IsOk() then
			local parentItemId=tree:GetItemParent(itemId)
			if parentItemId:IsOk() then
				local parentText=GetText(parentItemId)
				if parentText~=rootText then
					return parentText.."/"..tree:GetItemText(itemId)
				end
			end
			return tree:GetItemText(itemId)
		end
	end
	local selected={}
	if tree:HasFlag(wx.wxTR_MULTIPLE) then
		for i,treeItemId in ipairs(tree:GetSelections()) do
			push(selected,GetText(treeItemId))
		end
	else
		push(selected,GetText(tree:GetSelection()))
	end
	local focused=GetText(tree:GetFocusedItem())
	if verbose>1 then printf("GIT_PLUGIN:selected=%s,focused=%s\n",vist(selected),vis(focused)) end
	return selected,focused
end

function GIT_PLUGIN:GetSelectedTreeItemsForAction(action)
	local filenames={}
	for _,filename in ipairs(self:GetSelectedTreeItems()) do
		local entry=self:GetGitEntry(filename)
		local allowed=entry and GIT_STATUS[entry.status].allowed
		if allowed and allowed[action] then push(filenames,filename) end
	end
	return filenames
end

local function onMenuRefresh()
	DisplayOutputLn("git: onMenuRefresh() called")
	GIT_PLUGIN:UpdateGitStatus()
end

local function onMenuUpdate()
	GIT_PLUGIN:DoAskUpdate(GIT_PLUGIN:GetSelectedTreeItems())
end

local function onMenuPush()
	GIT_PLUGIN:DoAskPush()
end

local function onMenuCommit()
	DisplayOutputLn("git: onCommit() called")
	local selectedItemTexts=GIT_PLUGIN:GetSelectedTreeItemsForAction("commit")
	if selectedItemTexts and #selectedItemTexts>0 then
		GIT_PLUGIN:CreateDialog("Commit Files", "commit",selectedItemTexts,true,true)
	end
end

local function onMenuAdd()
	DisplayOutputLn("git: onAdd() called")
	GIT_PLUGIN:DoAskAdd(GIT_PLUGIN:GetSelectedTreeItemsForAction("add"))
end

local function onMenuRevert()
	DisplayOutputLn("git: onRevert() called")
	local selectedItemTexts=GIT_PLUGIN:GetSelectedTreeItemsForAction("revert")
	if selectedItemTexts and #selectedItemTexts>0 then
		GIT_PLUGIN:CreateDialog("Revert Files", "revert",selectedItemTexts,false,true)
	end
end

local function onMenuResolve()
	DisplayOutputLn("git: onResolve() called")
	local selectedItemTexts=GIT_PLUGIN:GetSelectedTreeItemsForAction("resolve")
	if selectedItemTexts and #selectedItemTexts>0 then
		GIT_PLUGIN:CreateDialog("Resolve Files", "resolve",selectedItemTexts,false,true)
	end
end

local function onMenuIgnore()
	GIT_PLUGIN:DoOnIgnore(GIT_PLUGIN:GetSelectedTreeItemsForAction("ignore"))
end

local function onMenuUnIgnore()
	GIT_PLUGIN:DoOnIgnore(GIT_PLUGIN:GetSelectedTreeItemsForAction("unignore"),true)
end

local function onMenuDelete()
	GIT_PLUGIN:DoAskDelete(GIT_PLUGIN:GetSelectedTreeItemsForAction("delete"))
end

local function onMenuDiff(event)
	printf("GIT_PLUGIN:onDiff(%s)\n",vis(event))
	-- is a xwCommandEvent
	local _,focused=GIT_PLUGIN:GetSelectedTreeItems()
	return GIT_PLUGIN:DoShowDiff(focused)
end

local function onMenuBlame(event)
	printf("GIT_PLUGIN:onBlame(%s)\n",vis(event))
	-- is a xwCommandEvent
	local _,focused=GIT_PLUGIN:GetSelectedTreeItems()
	return GIT_PLUGIN:DoShowBlame(focused)
end

function GIT_PLUGIN:CreateMenuBar()
	------------------------------------------------------------
	-- create a menu entry in the IDE
	------------------------------------------------------------
	local idemenubar=ide:GetMenuBar()
	local gitmenu = wx.wxMenu {
		{ ID_REFRESH , TR("Git refresh"), TR("Refresh Git tab")},
		{ ID_UPDATE  , TR("Git pull") , TR("Pull changes from the configured upstream branch")},
		{ ID_PUSH    , TR("Git push") , TR("Push commits to the configured upstream branch")},
	}
	self.gitmenu=gitmenu
	idemenubar:Append(gitmenu, "&Git")
	local mainframe=ide:GetMainFrame()
	mainframe:Connect(ID_REFRESH,	wx.wxEVT_COMMAND_MENU_SELECTED,onMenuRefresh)
	mainframe:Connect(ID_UPDATE,	wx.wxEVT_COMMAND_MENU_SELECTED,onMenuUpdate)
	mainframe:Connect(ID_PUSH,	wx.wxEVT_COMMAND_MENU_SELECTED,onMenuPush)

	-- connect all git actions to functions
	--]]
	------------------------------------------------------------
	-- connect all git actions available in the tree
	------------------------------------------------------------
	local tree=ide:GetProjectTree()
	tree:Connect(ID_UPDATE,	wx.wxEVT_COMMAND_MENU_SELECTED,onMenuUpdate)
	tree:Connect(ID_PUSH,	wx.wxEVT_COMMAND_MENU_SELECTED,onMenuPush)
	tree:Connect(ID_REVERT, wx.wxEVT_COMMAND_MENU_SELECTED,onMenuRevert)
	tree:Connect(ID_ADD, 	wx.wxEVT_COMMAND_MENU_SELECTED,onMenuAdd)
	tree:Connect(ID_DELETE, wx.wxEVT_COMMAND_MENU_SELECTED,onMenuDelete)
	tree:Connect(ID_RESOLVE,wx.wxEVT_COMMAND_MENU_SELECTED,onMenuResolve)
	tree:Connect(ID_COMMIT, wx.wxEVT_COMMAND_MENU_SELECTED,onMenuCommit)
	tree:Connect(ID_DIFF, 	wx.wxEVT_COMMAND_MENU_SELECTED,onMenuDiff)
	tree:Connect(ID_BLAME, 	wx.wxEVT_COMMAND_MENU_SELECTED,onMenuBlame)
	tree:Connect(ID_IGNORE,	wx.wxEVT_COMMAND_MENU_SELECTED,onMenuIgnore)
	tree:Connect(ID_UNIGNORE,	wx.wxEVT_COMMAND_MENU_SELECTED,onMenuUnIgnore)
end

function GIT_PLUGIN:onRegister()
	printf=function(...)
		local ok,msg=pcall(sprintf,...)
		msg=msg:gsub("%s+$","")
		DisplayOutputLn(msg)
	end
	if verbose>=1 then
		printf("GIT_PLUGIN:onRegister(%s)\n",vis(self))
		printf("sourcedir=%s\n",sourcedir)
	end


end

function GIT_PLUGIN:onUnRegister()
	if verbose>=1 then DisplayOutputLn("GIT_PLUGIN:onUnRegister()",  self) end
end


function GIT_PLUGIN:onProjectLoad(project_dir)
	if verbose>=1 then printf("GIT_PLUGIN:onProjectLoad(%s)",vis(project_dir)) end
	self.GitLogComments=nil
	self.WorkingDir=project_dir:gsub("[\\/]$","")
	local isGitDir=self.WorkingDir and is_git_dir(self.WorkingDir)
	self.isGitDir=isGitDir
	if isGitDir then
		self:CreateGitTab()
		self:CreateMenuBar()
		self:UpdateGitStatus()
	end
end

function GIT_PLUGIN:onProjectClose(project_dir)
	self.GitLogComments=nil
	self.WorkingDir=nil
	self.isGitDir=nil
	
	
	local idemenubar=ide:GetMenuBar()
	local gitmenupos=idemenubar:FindMenu("&Git")
	if gitmenupos>=0 then
		local gitmenu=idemenubar:Remove(gitmenupos)
	end

	if ide.RemovePanel and self.panel then
		ide:RemovePanel("gitpanel")
		self.panel=nil
	end
	DeleteCustomerPage(ide:GetOutputNotebook(), "GIT Pending Changes")
	
	--self:UpdateGitStatus()
	printf("GIT_PLUGIN:onProjectClose(%s)",vis(project_dir))
end

---[[ Uncomment this to see event names printed in the Output window


function GIT_PLUGIN:onMenuFiletree(menu,tree,event)
	if not self.isGitDir then return end

	if verbose>=1 then printf("GIT_PLUGIN:onMenuFiletree(%s,%s,%s)",vis(menu),vis(tree),vis(event))end
	local selected,focused=self:GetSelectedTreeItems()
	if #selected==0 then selected={focused} end
	local enables=self:GetEnablesForFiles(selected)
	if next(enables)==nil then return end
	menu:AppendSeparator();
	local gitmenu=self:CreateMenuFor(enables)
	menu:AppendSubMenu(gitmenu,"Git")
end

function GIT_PLUGIN:GetGitEntry(path)

	local WorkingDir=self.WorkingDir
	if not WorkingDir then return nil end -- no open project

	local gitStatusEntries=self.gitStatusEntries
	if not gitStatusEntries then return nil end -- no Git status yet

	-- make relative, if in working dir
	local wxFileName=wx.wxFileName(path)
	wxFileName:MakeRelativeTo(WorkingDir)
	path=wxFileName:GetFullPath():gsub("\\","/")
	return gitStatusEntries[path]
end

--
-- NOTE for the onFiletreeFilePreXXXX
-- return of false will make ZBS ignore the reqest
-- any other return will make ZBS handle the request
--

function GIT_PLUGIN:onFiletreeFilePreRename(tree,id,src,dst)

	if not self.isGitDir then
		return  -- let zbs do the job
	end

	printf("GIT_PLUGIN:onFiletreeFilePreRename(source=%s,dest=%s)",vis(src),vis(dst))
	local srcEntry=self:GetGitEntry(src)
	if not srcEntry or srcEntry.status=="unversioned" or srcEntry.status=="ignored" then return end
	local dstEntry=self:GetGitEntry(dst)
	if dstEntry then
		local msg=sprintf("dst %s is already tracked in Git\n",vis(dst))
		local btn=wx.wxMessageBox(msg,"Git",wx.wxCANCEL)
		return -- let zbs do the job
	end
	local cmd=git_command(self.WorkingDir,"mv -- "..quoteshell(src).." "..quoteshell(dst))
	local msg=sprintf("git mv\n%s : %s\n%s : %s\n%s",
		vis(src),vist(srcEntry),
		vis(dst),vist(dstEntry),
		cmd
	)
	local btn=wx.wxMessageBox(msg,"Git",wx.wxYES+wx.wxNO)
	if btn==wx.wxNO then return false end
	self:do_command(cmd,true)
	self:UpdateGitStatus()
	ide:GetProjectTree():RefreshChildren()
	return false
end

--GIN:onFiletreeFilePreDelete(
-- userdata: 0x40cb1340 [wxTreeCtrl(0x1272ee0, 381)],
-- userdata: 0x415abe60 [wxTreeItemId(0x178c3f0, 384)],"/home/proj/Lua/ZBS/zbs-git-tab/TESTSTAT/modified",nil)

function GIT_PLUGIN:onFiletreeFilePreDelete(tree,id,source)

	if not self.isGitDir then
		return  -- let zbs do the job
	end


	printf("GIT_PLUGIN:onFiletreeFilePreDelete(source=%s)",vis(source))
	--
	-- lookup entry
	--
	local sourceEntry=self:GetGitEntry(source)
	--
	-- if not in Git then let ZBS do its normal action
	--
	if sourceEntry==nil then return end
	--
	--
	--
	if sourceEntry.status=="unversioned" or sourceEntry.status=="ignored" then return end
	local cmd=git_command(self.WorkingDir,"rm -f -- "..quoteshell(source))
	local msg=sprintf("Delete %s from the working tree and stage its removal?\n%s\n%s",
		vis(source),vist(sourceEntry),cmd)
	local btn=wx.wxMessageBox(msg,"Git",wx.wxYES+wx.wxNO+wx.wxICON_EXCLAMATION)
	if btn==wx.wxNO then return false end
	self:do_command(cmd,true)
	self:UpdateGitStatus()
	ide:GetProjectTree():RefreshChildren()
	return false
end

--[[ this is of no use for us
function GIT_PLUGIN:onFiletreeFileDelete(a,b,c,d)
	printf("GIT_PLUGIN:onFiletreeFileDelete(%s,%s,%s,%s)",vis(a),vis(b),vis(c),vis(d))
end

function GIT_PLUGIN:onFiletreeFileRemove(a,b,c,d)
	printf("GIT_PLUGIN:onFiletreeFileRemove(%s,%s,%s,%s)",vis(a),vis(b),vis(c),vis(d))
end

function GIT_PLUGIN:onFiletreeFileAdd(a,b,c,d)
	printf("GIT_PLUGIN:onFiletreeFileAdd(%s,%s,%s,%s)",vis(a),vis(b),vis(c),vis(d))
end

function GIT_PLUGIN:onFiletreeFileRefresh(a,b,c,d)
	printf("GIT_PLUGIN:onFiletreeFileRefresh(%s,%s,%s,%s)",vis(a),vis(b),vis(c),vis(d))
end

function GIT_PLUGIN:onEditorPreSave(editor,filePath)
	printf("GIT_PLUGIN:onEditorPreSave(editor=%s,filePath=%s)",vis(editor),vis(filePath))
end
--]]

function GIT_PLUGIN:onEditorSave(editor)
	-- if not subversion
	if not self.isGitDir then return end

	if verbose>=1 then
		DisplayOutputLn("GIT_PLUGIN:onEditorSave()")
	end
	self:UpdateGitStatus()
end

--]]
--printf("---- end load Git_Plugin ----\n")
return GIT_PLUGIN

