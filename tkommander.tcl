#!/usr/bin/env wish
#
# TKommander - an orthodox (two-panel) file manager written in Tcl/Tk.
#
# In the spirit of Norton/Total/Double Commander, Krusader, emelFM ...
#
# Usage:  wish tkommander.tcl ?leftdir? ?rightdir?
#
# Requires Tcl/Tk 8.6+. Works on Linux, macOS and Windows.
#
# Press F1 inside the program for the list of key bindings.
#

if {![info exists ::fm::noMain]} {
    package require Tk 8.6
} elseif {![catch {package present Tk}]} {
    # Tk already loaded (e.g. GUI tests running under wish)
}

namespace eval fm {
    variable appName   "TKommander"
    variable version   1.1
    variable cfgFile   [file normalize [file join ~ .tkommander.conf]]
    variable active    left
    variable showHidden 0
    variable bookmarks {}
    variable cmdPrompt ""
    variable cmdHistory {}
    variable histPos   0
    variable typeBuf   ""
    variable typeAfter ""
    variable winCount  0
    variable saveSerial 0
    variable promptDone 0
    variable overwriteChoice ""
    variable cancelFlag 0
    variable menuSort  name
    variable menuRev   0
    variable hexMap    {}
    variable asciiMap  {}
    variable ibg #d9d9d9
    variable ifg black
    variable P         ;# per-panel state: P(side,key)
    array set P {}
    variable V         ;# viewer state
    array set V {}
    variable E         ;# editor state
    array set E {}
    variable wrap
    array set wrap {}
}

# ---------------------------------------------------------------------------
#  Small utilities
# ---------------------------------------------------------------------------

proc fm::other {side} {
    expr {$side eq "left" ? "right" : "left"}
}

proc fm::err {msg} {
    tk_messageBox -icon error -title "Error" -message $msg
}

proc fm::fmtSize {n} {
    if {$n < 1024} { return "$n B" }
    set v [expr {double($n)}]
    foreach unit {KB MB GB TB PB} {
        set v [expr {$v / 1024.0}]
        if {$v < 1024} break
    }
    return [format {%.1f %s} $v $unit]
}

proc fm::permString {mode isdir islink} {
    set s [expr {$islink ? "l" : ($isdir ? "d" : "-")}]
    set bits {r w x}
    for {set i 8} {$i >= 0} {incr i -1} {
        set ch [expr {(($mode >> $i) & 1) ? [lindex $bits [expr {(8 - $i) % 3}]] : "-"}]
        if {$i == 6 && (($mode >> 11) & 1)} {
            set ch [expr {$ch eq "x" ? "s" : "S"}]
        } elseif {$i == 3 && (($mode >> 10) & 1)} {
            set ch [expr {$ch eq "x" ? "s" : "S"}]
        } elseif {$i == 0 && (($mode >> 9) & 1)} {
            set ch [expr {$ch eq "x" ? "t" : "T"}]
        }
        append s $ch
    }
    return $s
}

proc fm::absPath {base path} {
    if {[string index $path 0] eq "~"} {
        if {![catch {file normalize $path} res]} {
            return $res
        }
        return [file normalize [file join $base "./$path"]]
    }
    return [file normalize [file join $base $path]]
}

# file exists follows symlinks and therefore misses dangling links. Treat a
# link itself as an existing destination when checking for overwrites.
proc fm::pathExists {path} {
    if {[file exists $path]} { return 1 }
    return [expr {![catch {file lstat $path st}]}]
}

# True when $path is an actual directory (not a symbolic link to a directory).
proc fm::isRealDir {path} {
    if {[catch {file lstat $path st}]} { return 0 }
    return [expr {$st(type) eq "directory"}]
}

# True when $candidate is equal to $ancestor or inside $ancestor.
# Both paths should be normalized.
proc fm::isSubpath {ancestor candidate} {
    set a [string trimright $ancestor /]
    set c [string trimright $candidate /]
    if {$a eq ""} {
        # Root directory "/" is an ancestor of every absolute Unix path.
        return [expr {[string index $candidate 0] eq "/"}]
    }
    if {$c eq $a} { return 1 }
    return [expr {[string first "$a/" $c] == 0}]
}

# File extension for sorting: dotfiles without a second dot (e.g. ".bashrc")
# have no extension rather than treating the whole name as an extension.
proc fm::fileExt {name} {
    if {[string index $name 0] eq "."} {
        set rest [string range $name 1 end]
        if {[string first . $rest] < 0} { return "" }
        return [file extension $rest]
    }
    return [file extension $name]
}

proc fm::shellQuote {s} {
    if {$::tcl_platform(platform) eq "windows"} {
        if {[regexp {[\s"&|<>^()%!]} $s]} {
            return "\"[string map [list \" \\\"] $s]\""
        }
        return $s
    }
    if {[regexp {[^A-Za-z0-9_./+=@:-]} $s]} {
        return "'[string map [list ' {'\''}] $s]'"
    }
    return $s
}

# All entries of a directory (full paths), optionally including hidden ones.
proc fm::listDir {dir {hidden 1}} {
    set res [glob -nocomplain -directory $dir -- *]
    if {$hidden} {
        catch {lappend res {*}[glob -nocomplain -directory $dir -- .*]}
        catch {lappend res {*}[glob -nocomplain -directory $dir -types hidden -- *]}
    }
    set out {}
    foreach f [lsort -unique $res] {
        set t [file tail $f]
        if {$t eq "." || $t eq ".."} continue
        lappend out $f
    }
    return $out
}

# Recursive {files dirs bytes} (does not follow symlinks). Counts $path itself.
proc fm::treeSize {path} {
    set nf 0; set nd 0; set bytes 0
    if {[catch {file lstat $path st}]} { return [list 0 0 0] }
    if {$st(type) eq "directory"} {
        incr nd
        foreach c [listDir $path] {
            lassign [treeSize $c] f d b
            incr nf $f; incr nd $d; incr bytes $b
        }
    } else {
        incr nf
        incr bytes $st(size)
    }
    return [list $nf $nd $bytes]
}

proc fm::center {w} {
    update idletasks
    set x [expr {[winfo rootx .] + ([winfo width .] - [winfo reqwidth $w]) / 2}]
    set y [expr {[winfo rooty .] + ([winfo height .] - [winfo reqheight $w]) / 3}]
    wm geometry $w +[expr {max($x, 0)}]+[expr {max($y, 0)}]
}

# ---------------------------------------------------------------------------
#  Modal single-line prompt. Returns the entered string or "" if cancelled.
# ---------------------------------------------------------------------------

proc fm::prompt {title msg {init ""}} {
    variable promptDone
    set w .prompt
    destroy $w
    toplevel $w
    wm title $w $title
    wm transient $w .
    ttk::label $w.l -text $msg -justify left
    ttk::entry $w.e -width 60
    $w.e insert 0 $init
    ttk::frame $w.b
    ttk::button $w.b.ok     -text OK     -command {set fm::promptDone 1}
    ttk::button $w.b.cancel -text Cancel -command {set fm::promptDone -1}
    pack $w.b.cancel $w.b.ok -side right -padx 4 -pady 6
    pack $w.l -fill x -padx 10 -pady {10 4}
    pack $w.e -fill x -padx 10
    pack $w.b -fill x -padx 6
    bind $w.e <Return> {set fm::promptDone 1}
    bind $w.e <KP_Enter> {set fm::promptDone 1}
    bind $w.b.ok <Return> {set fm::promptDone 1}
    bind $w.b.ok <KP_Enter> {set fm::promptDone 1}
    bind $w.b.cancel <Return> {set fm::promptDone -1}
    bind $w.b.cancel <KP_Enter> {set fm::promptDone -1}
    bind $w <Escape> {set fm::promptDone -1}
    wm protocol $w WM_DELETE_WINDOW {set fm::promptDone -1}
    set promptDone 0
    center $w
    update
    catch {grab $w}
    focus $w.e
    $w.e selection range 0 end
    $w.e icursor end
    vwait fm::promptDone
    set res ""
    if {$promptDone == 1 && [winfo exists $w.e]} { set res [$w.e get] }
    catch {grab release $w}
    destroy $w
    return $res
}

# Modal overwrite confirmation. Returns one of: overwrite, all, skip, cancel.
proc fm::confirmOverwrite {path {parent .}} {
    variable overwriteChoice
    set w .ask
    destroy $w
    toplevel $w
    wm title $w "Confirm overwrite"
    if {[winfo exists $parent]} { wm transient $w $parent }
    ttk::label $w.l -text "\"$path\"\nalready exists.\n\nOverwrite it?" \
        -justify left -wraplength 460
    ttk::frame $w.b
    ttk::button $w.b.ow   -text "Overwrite"     -command {set fm::overwriteChoice overwrite}
    ttk::button $w.b.all  -text "Overwrite All" -command {set fm::overwriteChoice all}
    ttk::button $w.b.skip -text "Skip"          -command {set fm::overwriteChoice skip}
    ttk::button $w.b.can  -text "Cancel"        -command {set fm::overwriteChoice cancel}
    pack $w.b.ow $w.b.all $w.b.skip $w.b.can -side left -padx 4 -pady 6
    pack $w.l -fill x -padx 12 -pady {12 6}
    pack $w.b -padx 8 -pady {0 6}
    foreach {btn choice} {ow overwrite all all skip skip can cancel} {
        bind $w.b.$btn <Return>   [list set fm::overwriteChoice $choice]
        bind $w.b.$btn <KP_Enter> [list set fm::overwriteChoice $choice]
    }
    bind $w <Escape> {set fm::overwriteChoice cancel}
    wm protocol $w WM_DELETE_WINDOW {set fm::overwriteChoice cancel}
    set overwriteChoice ""
    center $w
    update
    catch {grab $w}
    focus $w.b.skip
    vwait fm::overwriteChoice
    set res $overwriteChoice
    if {$res eq ""} { set res cancel }
    catch {grab release $w}
    destroy $w
    return $res
}

# ---------------------------------------------------------------------------
#  Progress dialog (used for multi-item operations)
# ---------------------------------------------------------------------------

proc fm::progressOpen {title total} {
    variable cancelFlag
    set cancelFlag 0
    set w .prog
    destroy $w
    toplevel $w
    wm title $w $title
    wm transient $w .
    ttk::label $w.l -text "" -width 60 -anchor w
    ttk::progressbar $w.p -maximum $total -length 420
    ttk::button $w.c -text Cancel -command {set fm::cancelFlag 1}
    pack $w.l -fill x -padx 10 -pady {10 4}
    pack $w.p -fill x -padx 10
    pack $w.c -pady 8
    bind $w <Escape> {set fm::cancelFlag 1}
    wm protocol $w WM_DELETE_WINDOW {set fm::cancelFlag 1}
    center $w
    update
    catch {grab $w}
}

proc fm::progressStep {text value} {
    if {![winfo exists .prog]} return
    .prog.l configure -text $text
    .prog.p configure -value $value
    update
}

proc fm::progressClose {} {
    catch {grab release .prog}
    destroy .prog
}

# ---------------------------------------------------------------------------
#  Text windows: output, viewer, editor
# ---------------------------------------------------------------------------

proc fm::textAppend {t str} {
    if {![winfo exists $t]} return
    $t configure -state normal
    $t insert end $str
    $t see end
    $t configure -state disabled
}

# Simple read-only text window. Returns the text widget.
proc fm::showText {title content} {
    variable winCount
    set w .txt[incr winCount]
    toplevel $w
    wm title $w $title
    wm geometry $w 760x480
    text $w.t -wrap none -font TkFixedFont -yscrollcommand [list $w.sy set] \
        -xscrollcommand [list $w.sx set]
    ttk::scrollbar $w.sy -command [list $w.t yview]
    ttk::scrollbar $w.sx -orient horizontal -command [list $w.t xview]
    ttk::button $w.close -text Close -command [list destroy $w]
    grid $w.t  -row 0 -column 0 -sticky nsew
    grid $w.sy -row 0 -column 1 -sticky ns
    grid $w.sx -row 1 -column 0 -sticky ew
    grid $w.close -row 2 -column 0 -columnspan 2 -pady 4
    grid rowconfigure $w 0 -weight 1
    grid columnconfigure $w 0 -weight 1
    $w.t insert end $content
    $w.t configure -state disabled
    bind $w <Escape> [list destroy $w]
    focus $w.t
    return $w.t
}

proc fm::hexdump {data} {
    variable hexMap
    variable asciiMap
    if {![llength $hexMap]} {
        for {set b 0} {$b < 256} {incr b} {
            set ch [binary format c $b]
            lappend hexMap $ch [format "%02x " $b]
            if {$b < 32 || $b > 126} {
                lappend asciiMap $ch .
            }
        }
    }
    set len [string length $data]
    if {$len == 0} { return "" }
    set allhex [string map $hexMap $data]
    set allascii [string map $asciiMap $data]
    set out {}
    for {set i 0; set h 0} {$i < $len} {incr i 16; incr h 48} {
        lappend out [format "%08x  %-48s %s" $i \
            [string range $allhex $h [expr {$h + 47}]] \
            [string range $allascii $i [expr {$i + 15}]]]
    }
    return [join $out \n]
}

proc fm::viewFocusFind {w} {
    focus $w.bar.e
    $w.bar.e selection range 0 end
    $w.bar.e icursor end
}

proc fm::viewFind {w {dir forward}} {
    set s [$w.bar.e get]
    if {$s eq ""} return
    set t $w.t
    if {$dir eq "backward"} {
        set start end
        if {"findpos" in [$t mark names]} { set start [$t index "findpos - 1 chars"] }
        set idx [$t search -backwards -nocase -- $s $start 1.0]
        if {$idx eq ""} { set idx [$t search -backwards -nocase -- $s end 1.0] }
    } else {
        set start 1.0
        if {"findpos" in [$t mark names]} { set start [$t index findpos] }
        set idx [$t search -nocase -- $s $start end]
        if {$idx eq ""} { set idx [$t search -nocase -- $s 1.0 end] }
    }
    if {$idx eq ""} { bell; return }
    set endIdx "$idx + [string length $s] chars"
    $t tag remove findhit 1.0 end
    $t tag add findhit $idx $endIdx
    $t tag raise findhit
    $t see $idx
    if {$dir eq "backward"} {
        $t mark set findpos $idx
    } else {
        $t mark set findpos "$idx + 1 chars"
    }
    if {[focus] eq $t} {
        $t mark set insert $idx
    }
}

proc fm::viewRender {w} {
    variable V
    set t $w.t
    $t configure -state normal
    $t delete 1.0 end
    if {$V($w,mode) eq "hex"} {
        set hexLimit 524288
        $t insert end [hexdump [string range $V($w,data) 0 [expr {$hexLimit - 1}]]]
        if {[string length $V($w,data)] > $hexLimit} {
            $t insert end "\n\n--- Hex view truncated at 512 KB ---"
        }
        $w.bar.mode configure -text "Text"
    } else {
        $t insert end [string map {\r\n \n} [encoding convertfrom utf-8 $V($w,data)]]
        $w.bar.mode configure -text "Hex"
    }
    $t configure -state disabled
    $t tag remove findhit 1.0 end
    $t mark unset findpos
}

proc fm::viewToggle {w} {
    variable V
    set V($w,mode) [expr {$V($w,mode) eq "hex" ? "text" : "hex"}]
    viewRender $w
}

proc fm::viewWrap {w} {
    variable wrap
    $w.t configure -wrap [expr {$wrap($w) ? "word" : "none"}]
}

proc fm::viewFile {path} {
    variable winCount
    variable V
    variable wrap
    if {![file isfile $path]} {
        err "Cannot view non-regular file:\n$path"
        return
    }
    set fd ""
    if {[catch {
        set fd [open $path rb]
        set data [read $fd 2097152]
        set more [expr {![eof $fd]}]
    } e]} {
        if {$fd ne ""} { catch {close $fd} }
        err $e
        return
    }
    catch {close $fd}
    set w .view[incr winCount]
    toplevel $w
    set ttl "View: $path"
    if {$more} { append ttl "  (first 2 MB only)" }
    wm title $w $ttl
    wm geometry $w 820x600
    set V($w,data) $data
    set V($w,mode) [expr {[string first \0 [string range $data 0 8191]] >= 0 ? "hex" : "text"}]
    set wrap($w) 0

    text $w.t -wrap none -font TkFixedFont -yscrollcommand [list $w.sy set] \
        -xscrollcommand [list $w.sx set]
    $w.t tag configure findhit -background #ffe066 -foreground black
    ttk::scrollbar $w.sy -command [list $w.t yview]
    ttk::scrollbar $w.sx -orient horizontal -command [list $w.t xview]
    ttk::frame $w.bar
    ttk::button $w.bar.mode -text Hex -command [list fm::viewToggle $w]
    ttk::checkbutton $w.bar.wrap -text Wrap -variable fm::wrap($w) \
        -command [list fm::viewWrap $w]
    ttk::label $w.bar.l -text "Find:"
    ttk::entry $w.bar.e -width 24
    ttk::button $w.bar.close -text Close -command [list destroy $w]
    pack $w.bar.mode $w.bar.wrap $w.bar.l -side left -padx 4
    pack $w.bar.e -side left -padx 2
    pack $w.bar.close -side right -padx 4
    grid $w.t  -row 0 -column 0 -sticky nsew
    grid $w.sy -row 0 -column 1 -sticky ns
    grid $w.sx -row 1 -column 0 -sticky ew
    grid $w.bar -row 2 -column 0 -columnspan 2 -sticky ew -pady 3
    grid rowconfigure $w 0 -weight 1
    grid columnconfigure $w 0 -weight 1

    bind $w.bar.e <Return>   [list fm::viewFind $w forward]
    bind $w.bar.e <KP_Enter> [list fm::viewFind $w forward]
    bind $w.bar.e <Escape>   "[list focus $w.t]; break"
    bind $w <F7>             "[list fm::viewFocusFind $w]; break"
    bind $w <Control-f>      "[list fm::viewFocusFind $w]; break"
    bind $w <Control-F>      "[list fm::viewFocusFind $w]; break"
    bind $w <F3>             [list destroy $w]
    bind $w <F10>            [list destroy $w]
    bind $w <Escape>         [list destroy $w]
    bind $w.t <q>            [list destroy $w]
    bind $w.t <n>            [list fm::viewFind $w forward]
    bind $w.t <N>            [list fm::viewFind $w backward]
    bind $w <Destroy>        [list fm::viewCleanup $w %W]
    viewRender $w
    focus $w.t
}

proc fm::viewCleanup {w src} {
    variable V
    variable wrap
    if {$src ne $w} return
    array unset V $w,*
    unset -nocomplain wrap($w)
}

proc fm::editMod {w} {
    variable E
    if {![winfo exists $w.t]} return
    set mark [expr {[$w.t edit modified] ? "* " : ""}]
    wm title $w "${mark}Edit: $E($w,path)"
}

proc fm::editSave {w} {
    variable E
    set txt [$w.t get 1.0 end-1c]
    if {$E($w,crlf)} { set txt [string map {\n \r\n} $txt] }
    if {[catch {writeFile $E($w,path) [encoding convertto utf-8 $txt]} e]} {
        err "Cannot save file:\n$e"
        return 0
    }
    $w.t edit modified 0
    editMod $w
    refreshBoth
    return 1
}

# Save regular files through a sibling temporary file, so a failed write
# leaves the previous contents intact. Symlinks are written through to retain
# the editor's normal target-file behavior.
proc fm::writeFile {path bytes} {
    variable saveSerial
    set link 0
    if {![catch {file lstat $path st}]} {
        set link [expr {$st(type) eq "link"}]
    }
    if {!$link && [file isdirectory $path]} {
        error "Cannot write to a directory: $path"
    }

    if {$link} {
        set fd [open $path wb]
        set code [catch {
            fconfigure $fd -translation binary -encoding binary
            puts -nonewline $fd $bytes
            flush $fd
            close $fd
            set fd ""
        } message]
        if {$fd ne ""} { catch {close $fd} }
        if {$code} { return -code error $message }
        return
    }

    set dir [file dirname $path]
    set fd ""
    set tmp ""
    set lastErr ""
    for {set attempt 0} {$attempt < 100} {incr attempt} {
        set candidate [file join $dir ".[file tail $path].[pid].[clock clicks].[incr saveSerial].tmp"]
        if {![catch {set fd [open $candidate {WRONLY CREAT EXCL} 0666]} lastErr]} {
            set tmp $candidate
            break
        }
        if {[lindex $::errorCode 0] ne "POSIX" || [lindex $::errorCode 1] ne "EEXIST"} {
            break
        }
    }
    if {$fd eq ""} {
        if {$lastErr ne ""} {
            error $lastErr
        }
        error "Cannot create a temporary file beside $path"
    }

    set code [catch {
        fconfigure $fd -translation binary -encoding binary
        puts -nonewline $fd $bytes
        flush $fd
        close $fd
        set fd ""
        if {![catch {file lstat $path st}]} {
            catch {file attributes $tmp -permissions [format %04o [expr {$st(mode) & 07777}]]}
        }
        file rename -force -- $tmp $path
        set tmp ""
    } message]
    if {$fd ne ""} { catch {close $fd} }
    if {$tmp ne ""} { catch {file delete -force -- $tmp} }
    if {$code} { return -code error $message }
}

proc fm::editCleanup {w src} {
    variable E
    variable wrap
    if {$src ne $w} return
    array unset E $w,*
    unset -nocomplain wrap($w)
}

proc fm::editCursor {w} {
    if {![winfo exists $w.t] || ![winfo exists $w.bar.pos]} return
    lassign [split [$w.t index insert] .] ln col
    $w.bar.pos configure -text "Ln $ln, Col [expr {$col + 1}]"
}

proc fm::editClose {w} {
    variable E
    if {[$w.t edit modified]} {
        set r [tk_messageBox -parent $w -type yesnocancel -icon question \
            -title "Unsaved changes" \
            -message "Save changes to [file tail $E($w,path)]?"]
        if {$r eq "cancel"} return
        if {$r eq "yes" && ![editSave $w]} return
    }
    array unset E $w,*
    destroy $w
}

proc fm::editFile {path} {
    variable winCount
    variable E
    variable wrap
    set path [file normalize $path]
    foreach key [array names E *,path] {
        set existing [string range $key 0 [expr {[string last , $key] - 1}]]
        if {$E($key) eq $path && [winfo exists $existing]} {
            raise $existing
            focus $existing.t
            return
        }
    }
    set data ""
    if {[file exists $path]} {
        if {![file isfile $path]} {
            err "Cannot edit non-regular file:\n$path"
            return
        }
        if {[file size $path] > 5242880} {
            set r [tk_messageBox -type yesno -icon warning -message \
                "This file is larger than 5 MB. Open it in the editor anyway?"]
            if {$r ne "yes"} return
        }
        set fd ""
        if {[catch {
            set fd [open $path rb]
            set data [read $fd]
        } e]} {
            if {$fd ne ""} { catch {close $fd} }
            err $e
            return
        }
        catch {close $fd}
        if {[string first \0 [string range $data 0 8191]] >= 0} {
            set r [tk_messageBox -type yesno -icon warning -message \
                "This looks like a binary file. Edit it as text anyway?"]
            if {$r ne "yes"} return
        }
    }
    set crlf [expr {[string first \r\n $data] >= 0}]
    set data [string map {\r\n \n} [encoding convertfrom utf-8 $data]]

    set w .edit[incr winCount]
    toplevel $w
    wm geometry $w 820x600
    set E($w,path) $path
    set E($w,crlf) $crlf
    set wrap($w) 0

    text $w.t -wrap none -font TkFixedFont -undo 1 -yscrollcommand [list $w.sy set] \
        -xscrollcommand [list $w.sx set]
    $w.t tag configure findhit -background #ffe066 -foreground black
    ttk::scrollbar $w.sy -command [list $w.t yview]
    ttk::scrollbar $w.sx -orient horizontal -command [list $w.t xview]
    ttk::frame $w.bar
    ttk::button $w.bar.save -text "Save (Ctrl+S)" -command [list fm::editSave $w]
    ttk::checkbutton $w.bar.wrap -text Wrap -variable fm::wrap($w) \
        -command [list fm::viewWrap $w]
    ttk::label $w.bar.l -text "Find:"
    ttk::entry $w.bar.e -width 24
    ttk::label $w.bar.pos -text "Ln 1, Col 1" -width 14 -anchor e
    ttk::button $w.bar.close -text "Close (Esc)" -command [list fm::editClose $w]
    pack $w.bar.save $w.bar.wrap $w.bar.l -side left -padx 4
    pack $w.bar.e -side left -padx 2
    pack $w.bar.close -side right -padx 4
    pack $w.bar.pos -side right -padx 6
    grid $w.t  -row 0 -column 0 -sticky nsew
    grid $w.sy -row 0 -column 1 -sticky ns
    grid $w.sx -row 1 -column 0 -sticky ew
    grid $w.bar -row 2 -column 0 -columnspan 2 -sticky ew -pady 3
    grid rowconfigure $w 0 -weight 1
    grid columnconfigure $w 0 -weight 1

    $w.t insert 1.0 $data
    $w.t mark set insert 1.0
    $w.t edit reset
    $w.t edit modified 0
    bind $w.t <<Modified>> [list fm::editMod $w]
    bind $w.t <KeyRelease> [list fm::editCursor $w]
    bind $w.t <ButtonRelease-1> [list fm::editCursor $w]
    bind $w.bar.e <Return>   [list fm::viewFind $w forward]
    bind $w.bar.e <KP_Enter> [list fm::viewFind $w forward]
    bind $w.bar.e <Escape>   "[list focus $w.t]; break"
    bind $w <Control-s>  "[list fm::editSave $w]; break"
    bind $w <Control-S>  "[list fm::editSave $w]; break"
    bind $w <F2>         "[list fm::editSave $w]; break"
    bind $w <Control-f>  "[list fm::viewFocusFind $w]; break"
    bind $w <Control-F>  "[list fm::viewFocusFind $w]; break"
    bind $w <F3>         "[list fm::viewFind $w forward]; break"
    bind $w <Shift-F3>   "[list fm::viewFind $w backward]; break"
    bind $w <F10>        [list fm::editClose $w]
    bind $w <Escape>     [list fm::editClose $w]
    bind $w <Destroy>    [list fm::editCleanup $w %W]
    wm protocol $w WM_DELETE_WINDOW [list fm::editClose $w]
    editMod $w
    editCursor $w
    focus $w.t
}

# ---------------------------------------------------------------------------
#  Directory listing
# ---------------------------------------------------------------------------

proc fm::cmp {col rev a b} {
    lassign $a an ad as am
    lassign $b bn bd bs bm
    if {$ad != $bd} { return [expr {$ad ? -1 : 1}] }
    switch -- $col {
        size    { set r [expr {$as < $bs ? -1 : ($as > $bs ? 1 : 0)}] }
        date    { set r [expr {$am < $bm ? -1 : ($am > $bm ? 1 : 0)}] }
        ext     { set r [string compare -nocase [fileExt $an] [fileExt $bn]] }
        default { set r [string compare -nocase $an $bn] }
    }
    if {$r == 0} { set r [string compare -nocase $an $bn] }
    if {$r == 0} { set r [string compare $an $bn] }
    return [expr {$rev ? -$r : $r}]
}

proc fm::tagFor {side id} {
    variable P
    lassign [dict get $P($side,items) $id] name isdir size mtime islink
    if {[dict exists $P($side,marked) $name]} { return marked }
    if {$islink} { return link }
    if {$isdir}  { return dir }
    if {[string index $name 0] eq "."} { return hidden }
    return file
}

proc fm::addItem {side name isdir size mtime islink perm} {
    variable P
    set t .main.$side.tree
    if {$isdir} {
        if {$name eq ".."} {
            set sz "<UP>"
        } elseif {[dict exists $P($side,dsize) $name]} {
            set sz [fmtSize [dict get $P($side,dsize) $name]]
        } else {
            set sz "<DIR>"
        }
    } else {
        set sz [fmtSize $size]
    }
    set dt ""
    if {$mtime ne ""} { set dt [clock format $mtime -format {%Y-%m-%d %H:%M}] }
    set id [$t insert {} end -text $name -values [list $sz $dt $perm]]
    dict set P($side,items) $id [list $name $isdir $size $mtime $islink]
    dict set P($side,byname) $name $id
    $t item $id -tags [tagFor $side $id]
    return $id
}

proc fm::updateHeadings {side} {
    variable P
    set t .main.$side.tree
    set arrow [expr {$P($side,rev) ? " \u25BC" : " \u25B2"}]
    set eff $P($side,sort)
    if {$eff eq "ext"} { set eff name }
    foreach {col label key} {#0 Name name size Size size date Date date} {
        set txt $label
        if {$eff eq $key} { append txt $arrow }
        if {$key eq "name" && $P($side,sort) eq "ext"} { append txt " (ext)" }
        $t heading $col -text $txt
    }
}

proc fm::updateStatus {side} {
    variable P
    set nf 0; set nd 0; set bytes 0; set mf 0; set md 0; set mbytes 0
    dict for {id e} $P($side,items) {
        lassign $e name isdir size
        if {$name eq ".."} continue
        set m [dict exists $P($side,marked) $name]
        if {$isdir} {
            incr nd
            set ds 0
            if {[dict exists $P($side,dsize) $name]} {
                set ds [dict get $P($side,dsize) $name]
                incr bytes $ds
            }
            if {$m} {
                incr md
                incr mbytes $ds
            }
        } else {
            incr nf
            incr bytes $size
            if {$m} { incr mf; incr mbytes $size }
        }
    }
    .main.$side.status configure -text [format "%s / %s in %d / %d file(s), %d / %d dir(s)" \
        [fmtSize $mbytes] [fmtSize $bytes] $mf $nf $md $nd]
}

proc fm::curEntry {{side ""}} {
    variable P
    variable active
    if {$side eq ""} { set side $active }
    set sel [.main.$side.tree selection]
    if {$sel eq ""} { return {} }
    set id [lindex $sel 0]
    if {![dict exists $P($side,items) $id]} { return {} }
    return [dict get $P($side,items) $id]
}

proc fm::refresh {side {select ""}} {
    variable P
    variable active
    variable showHidden
    set t .main.$side.tree
    set dir $P($side,path)
    # If the directory vanished, climb up to the nearest existing parent.
    while {![file isdirectory $dir] && [file dirname $dir] ne $dir} {
        set dir [file dirname $dir]
    }
    if {$dir ne $P($side,path)} {
        set P($side,path) $dir
        set P($side,dsize)  [dict create]
        set P($side,marked) [dict create]
        if {$side eq $active} updatePrompt
    }

    if {$select eq ""} {
        set cur [curEntry $side]
        if {[llength $cur]} { set select [lindex $cur 0] }
    }
    set idx 0
    set sel [$t selection]
    if {$sel ne ""} { set idx [$t index [lindex $sel 0]] }

    $t delete [$t children {}]
    set P($side,items)  [dict create]
    set P($side,byname) [dict create]

    set entries {}
    foreach f [listDir $dir $showHidden] {
        if {[catch {file lstat $f st}]} continue
        set name   [file tail $f]
        set islink [expr {$st(type) eq "link"}]
        set isdir  [file isdirectory $f]
        if {$isdir} {
            set sz [expr {[dict exists $P($side,dsize) $name] ? [dict get $P($side,dsize) $name] : 0}]
        } else {
            set sz $st(size)
        }
        lappend entries [list $name $isdir $sz $st(mtime) $islink \
            [permString $st(mode) $isdir $islink]]
        unset st
    }
    set entries [lsort -command [list fm::cmp $P($side,sort) $P($side,rev)] $entries]

    if {[file dirname $dir] ne $dir} {
        addItem $side .. 1 0 "" 0 ""
    }
    foreach e $entries { addItem $side {*}$e }

    dict for {n _} $P($side,marked) {
        if {![dict exists $P($side,byname) $n]} { dict unset P($side,marked) $n }
    }

    set target ""
    if {$select ne "" && [dict exists $P($side,byname) $select]} {
        set target [dict get $P($side,byname) $select]
    } else {
        set kids [$t children {}]
        if {[llength $kids]} {
            set target [lindex $kids [expr {min($idx, [llength $kids] - 1)}]]
        }
    }
    if {$target ne ""} {
        $t selection set $target
        $t focus $target
        $t see $target
    }
    updateHeadings $side
    updateStatus $side
}

proc fm::refreshBoth {} {
    variable P
    set P(left,dsize)  [dict create]
    set P(right,dsize) [dict create]
    refresh left
    refresh right
}

proc fm::resetTypeAhead {} {
    variable typeBuf
    variable typeAfter
    set typeBuf ""
    after cancel $typeAfter
    set typeAfter ""
}

proc fm::cd {side dir {select ""}} {
    variable P
    variable active
    if {[catch {file normalize $dir} dir]} {
        err "Invalid directory:\n$dir"
        return 0
    }
    if {![file isdirectory $dir]} { err "Not a directory:\n$dir"; return 0 }
    if {![file readable $dir] ||
        ($::tcl_platform(platform) ne "windows" && ![file executable $dir])} {
        err "Cannot access directory:\n$dir"
        return 0
    }
    if {$dir ne $P($side,path)} {
        set P($side,prev)   $P($side,path)
        set P($side,dsize)  [dict create]
        set P($side,marked) [dict create]
    }
    resetTypeAhead
    set P($side,path) $dir
    refresh $side $select
    if {$side eq $active} updatePrompt
    return 1
}

proc fm::cdActive {dir} {
    variable active
    cd $active $dir
}

proc fm::up {{side ""}} {
    variable active
    variable P
    if {$side eq ""} { set side $active }
    set dir $P($side,path)
    set parent [file dirname $dir]
    if {$parent eq $dir} return
    cd $side $parent [file tail $dir]
}

proc fm::cdRoot {} {
    variable active
    variable P
    set dir [file normalize $P($active,path)]
    while {[file dirname $dir] ne $dir} {
        set dir [file dirname $dir]
    }
    cd $active $dir
}

proc fm::cdHome {} {
    variable active
    cd $active [file normalize ~]
}

proc fm::gotoPrompt {{side ""}} {
    variable active
    variable P
    if {$side eq ""} { set side $active }
    set d [prompt "Change directory" "Go to directory:" $P($side,path)]
    if {$d eq ""} return
    cd $side [absPath $P($side,path) $d]
}

proc fm::enter {{side ""}} {
    variable active
    variable P
    if {$side eq ""} { set side $active }
    set cur [curEntry $side]
    if {![llength $cur]} return
    lassign $cur name isdir
    if {$name eq ".."} { up $side; return }
    set full [file join $P($side,path) $name]
    if {$isdir} {
        cd $side $full
    } else {
        openExternal $full
    }
}

proc fm::onDouble {side w x y} {
    if {[$w identify region $x $y] in {tree cell}} {
        setActive $side
        enter $side
    }
}

proc fm::openExternal {path} {
    if {$::tcl_platform(platform) eq "windows"} {
        if {[catch {exec {*}[auto_execok start] "" [file nativename $path] &} e]} {
            err "Cannot open:\n$path\n\n$e"
        }
    } elseif {$::tcl_platform(os) eq "Darwin"} {
        if {[catch {exec open -- $path >/dev/null 2>/dev/null &} e]} {
            err "Cannot open:\n$path\n\n$e"
        }
    } else {
        if {[catch {exec xdg-open $path >/dev/null 2>/dev/null &} e]} {
            err "Cannot open:\n$path\n\n$e"
        }
    }
}

# ---------------------------------------------------------------------------
#  Panels: focus, sorting, marking
# ---------------------------------------------------------------------------

proc fm::updatePrompt {} {
    variable active
    variable P
    variable cmdPrompt
    set p $P($active,path)
    if {[string length $p] > 28} { set p "\u2026[string range $p end-26 end]" }
    set cmdPrompt "$p>"
}

proc fm::setActive {side} {
    variable active
    variable ibg
    variable ifg
    if {$side ne $active} { resetTypeAhead }
    set active $side
    foreach s {left right} {
        if {![winfo exists .main.$s.path]} continue
        if {$s eq $side} {
            .main.$s.path configure -background #1c71d8 -foreground white
        } else {
            .main.$s.path configure -background $ibg -foreground $ifg
        }
    }
    updatePrompt
}

proc fm::goPanel {side} {
    setActive $side
    focus .main.$side.tree
}

proc fm::focusPanel {} {
    variable active
    focus .main.$active.tree
}

proc fm::switchPanel {} {
    variable active
    goPanel [other $active]
}

proc fm::swapPanels {} {
    variable P
    set a $P(left,path)
    set b $P(right,path)
    cd left $b
    cd right $a
}

proc fm::mirror {} {
    variable active
    variable P
    cd [other $active] $P($active,path)
}

proc fm::sortBy {side col} {
    variable P
    if {$P($side,sort) eq $col} {
        set P($side,rev) [expr {!$P($side,rev)}]
    } else {
        set P($side,sort) $col
        set P($side,rev) 0
    }
    refresh $side
}

proc fm::setSort {col} {
    variable active
    variable P
    set P($active,sort) $col
    set P($active,rev) 0
    refresh $active
}

proc fm::toggleReverse {} {
    variable active
    variable P
    set P($active,rev) [expr {!$P($active,rev)}]
    refresh $active
}

proc fm::syncSortMenu {} {
    variable active
    variable P
    variable menuSort
    variable menuRev
    set menuSort $P($active,sort)
    set menuRev  $P($active,rev)
}

proc fm::toggleHidden {} {
    variable showHidden
    set showHidden [expr {!$showHidden}]
    refreshBoth
}

proc fm::moveCursor {d} {
    variable active
    set t .main.$active.tree
    set sel [$t selection]
    if {$sel eq ""} return
    set id [lindex $sel 0]
    set nxt [expr {$d > 0 ? [$t next $id] : [$t prev $id]}]
    if {$nxt ne ""} {
        $t selection set $nxt
        $t focus $nxt
        $t see $nxt
    }
}

proc fm::setMark {side name on} {
    variable P
    if {$name eq ".."} return
    if {$on} {
        dict set P($side,marked) $name 1
    } else {
        dict unset P($side,marked) $name
    }
    if {[dict exists $P($side,byname) $name]} {
        set id [dict get $P($side,byname) $name]
        .main.$side.tree item $id -tags [tagFor $side $id]
    }
}

proc fm::calcDirSize {side name {force 0}} {
    variable P
    if {!$force && [dict exists $P($side,dsize) $name]} return
    . configure -cursor watch
    update idletasks
    lassign [treeSize [file join $P($side,path) $name]] nf nd bytes
    . configure -cursor ""
    dict set P($side,dsize) $name $bytes
    if {[dict exists $P($side,byname) $name]} {
        .main.$side.tree set [dict get $P($side,byname) $name] size [fmtSize $bytes]
    }
}

proc fm::markCurrent {{calc 0}} {
    variable active
    variable P
    set cur [curEntry]
    if {![llength $cur]} return
    lassign $cur name isdir
    if {$name ne ".."} {
        if {$calc && $isdir} { calcDirSize $active $name }
        setMark $active $name [expr {![dict exists $P($active,marked) $name]}]
        updateStatus $active
    }
    moveCursor 1
}

proc fm::selectGroup {on} {
    variable active
    variable P
    set mask [prompt [expr {$on ? "Select group" : "Unselect group"}] \
        "File mask (e.g. *.txt;*.log):" "*"]
    if {$mask eq ""} return
    dict for {id e} $P($active,items) {
        lassign $e name isdir
        if {$isdir} continue
        foreach pat [split $mask " ;"] {
            if {$pat ne "" && [string match -nocase $pat $name]} {
                setMark $active $name $on
                break
            }
        }
    }
    updateStatus $active
}

proc fm::invertMarks {} {
    variable active
    variable P
    dict for {id e} $P($active,items) {
        lassign $e name isdir
        if {$isdir} continue
        setMark $active $name [expr {![dict exists $P($active,marked) $name]}]
    }
    updateStatus $active
}

proc fm::markAll {} {
    variable active
    variable P
    dict for {id e} $P($active,items) { setMark $active [lindex $e 0] 1 }
    updateStatus $active
}

proc fm::unmarkAll {} {
    variable active
    variable P
    set P($active,marked) [dict create]
    dict for {id e} $P($active,items) {
        .main.$active.tree item $id -tags [tagFor $active $id]
    }
    updateStatus $active
}

# Names the next operation applies to: marked items, or the one under cursor.
proc fm::opSources {side} {
    variable P
    set names [dict keys $P($side,marked)]
    if {![llength $names]} {
        set cur [curEntry $side]
        if {[llength $cur] && [lindex $cur 0] ne ".."} { set names [list [lindex $cur 0]] }
    }
    return $names
}

# Type-ahead: typing letters jumps to the first matching file name.
# Repeating the same character cycles through names starting with it when no
# longer prefix matches.
proc fm::typeAhead {side ch state} {
    variable P
    variable typeBuf
    variable typeAfter
    if {[string length $ch] != 1 || ![string is graph $ch]} return
    if {($state & 4) || ($state & 8)} return
    append typeBuf $ch
    after cancel $typeAfter
    set typeAfter [after 1200 {set fm::typeBuf ""}]
    set t .main.$side.tree
    set kids [$t children {}]
    if {![llength $kids]} return
    set len [string length $typeBuf]
    foreach id $kids {
        set n [lindex [dict get $P($side,items) $id] 0]
        if {$n eq ".."} continue
        if {[string equal -nocase -length $len $typeBuf $n]} {
            $t selection set $id
            $t focus $id
            $t see $id
            return
        }
    }
    # If repeated single character (e.g. "aa") had no prefix match, cycle
    # to the next entry starting with that character after the current row.
    if {$len > 1 && [string equal -nocase $typeBuf [string repeat $ch $len]]} {
        set typeBuf $ch
        set sel [$t selection]
        set pos [expr {$sel ne "" ? [lsearch -exact $kids [lindex $sel 0]] : -1}]
        set ordered [concat [lrange $kids [expr {$pos + 1}] end] [lrange $kids 0 $pos]]
        foreach id $ordered {
            set n [lindex [dict get $P($side,items) $id] 0]
            if {$n eq ".."} continue
            if {[string equal -nocase -length 1 $ch $n]} {
                $t selection set $id
                $t focus $id
                $t see $id
                return
            }
        }
    }
}

# ---------------------------------------------------------------------------
#  File operations
# ---------------------------------------------------------------------------

proc fm::copyItem {from to} {
    set from [file normalize $from]
    set to [file normalize $to]

    if {[catch {file lstat $from st}]} {
        error "Cannot inspect source: $from"
    }

    # Copying a file or link to a parent directory means "place it inside".
    # If the destination already has the source's name and is itself a
    # directory, it is a conflict rather than a request to create a child.
    if {$st(type) ne "directory" && [file isdirectory $to] &&
        [file tail $to] ne [file tail $from]} {
        set to [file join $to [file tail $from]]
    }

    if {$from eq $to} {
        error "Source and destination are identical: $from"
    }

    if {$st(type) eq "link"} {
        if {[pathExists $to]} {
            if {[isRealDir $to]} {
                error "Cannot overwrite directory with link: $to"
            }
            file delete -force -- $to
        }
        if {[catch {file link -symbolic $to [file readlink $from]} e]} {
            error "Cannot copy symbolic link $from: $e"
        }
        return
    }

    if {$st(type) eq "directory"} {
        if {[isSubpath $from $to]} {
            error "Cannot copy a directory into itself: $from"
        }
        if {[isRealDir $to]} {
            # Merge into an existing directory.
            foreach c [listDir $from] {
                copyItem $c [file join $to [file tail $c]]
            }
        } else {
            if {[pathExists $to]} { file delete -force -- $to }
            file mkdir $to
            foreach c [listDir $from] {
                copyItem $c [file join $to [file tail $c]]
            }
        }
        return
    }

    if {[pathExists $to]} {
        if {[isRealDir $to]} {
            error "Cannot overwrite directory with file: $to"
        }
        file delete -force -- $to
    }
    set parent [file dirname $to]
    if {![file isdirectory $parent]} {
        error "Destination directory does not exist: $parent"
    }
    file copy -force -- $from $to
}

proc fm::moveItem {from to} {
    set from [file normalize $from]
    set to [file normalize $to]

    if {[catch {file lstat $from st}]} {
        error "Cannot inspect source: $from"
    }

    set fromIsDir [expr {$st(type) eq "directory"}]
    if {!$fromIsDir && [file isdirectory $to] &&
        [file tail $to] ne [file tail $from]} {
        set to [file join $to [file tail $from]]
    }

    if {$from eq $to} {
        error "Source and destination are identical: $from"
    }

    if {$fromIsDir && [isSubpath $from $to]} {
        error "Cannot move a directory into itself: $from"
    }

    if {!$fromIsDir && [isRealDir $to]} {
        error "Cannot overwrite directory with $st(type): $to"
    }

    if {$fromIsDir && [isRealDir $to]} {
        copyItem $from $to
        file delete -force -- $from
        return
    }
    if {[catch {file rename -force -- $from $to}]} {
        # e.g. across file systems or replacing a non-directory with a directory
        copyItem $from $to
        file delete -force -- $from
    }
}

proc fm::showErrors {errors} {
    set n [llength $errors]
    set txt [join [lrange $errors 0 14] "\n"]
    if {$n > 15} { append txt "\n... and [expr {$n - 15}] more" }
    err "$n operation(s) failed:\n\n$txt"
}

proc fm::transfer {mode} {
    variable active
    variable P
    variable cancelFlag
    set src $active
    set dst [other $src]
    set names [opSources $src]
    if {![llength $names]} return
    set srcdir $P($src,path)
    set dstdir $P($dst,path)
    set verb [expr {$mode eq "copy" ? "Copy" : "Move"}]
    set n [llength $names]
    set what [expr {$n == 1 ? "\"[lindex $names 0]\"" : "$n selected items"}]

    set target [prompt $verb "$verb $what to:" $dstdir]
    if {$target eq ""} return
    set target [absPath $dstdir $target]

    if {$n > 1 && ![pathExists $target]} {
        set r [tk_messageBox -type yesno -icon question -title $verb \
            -message "Directory\n$target\ndoes not exist. Create it?"]
        if {$r ne "yes"} return
        if {[catch {file mkdir $target} e]} { err $e; return }
    }
    set intoDir [expr {[file isdirectory $target] || $n > 1}]
    if {$intoDir && ![file isdirectory $target]} {
        err "Target is not a directory:\n$target"
        return
    }

    set policy ask
    set errors {}
    set i 0
    set useProg [expr {$n > 1}]
    if {$useProg} { progressOpen $verb $n }
    . configure -cursor watch
    foreach name $names {
        if {$useProg} {
            progressStep "$verb: $name" $i
            if {$cancelFlag} break
        }
        incr i
        set from [file join $srcdir $name]
        set to [expr {$intoDir ? [file join $target $name] : $target}]
        set nfrom [file normalize $from]
        set nto [file normalize $to]
        if {$nfrom eq $nto} {
            lappend errors "$name: source and destination are identical"
            continue
        }
        if {[isRealDir $from] && [isSubpath $nfrom $nto]} {
            lappend errors "$name: cannot $mode a directory into itself"
            continue
        }
        if {[pathExists $to]} {
            if {$policy eq "ask"} {
                set parent [expr {$useProg ? ".prog" : "."}]
                set r [confirmOverwrite $to $parent]
                switch -- $r {
                    overwrite {}
                    all    { set policy all }
                    skip   { continue }
                    default { set cancelFlag 1; break }
                }
            }
        }
        if {[catch {
            if {$mode eq "copy"} { copyItem $from $to } else { moveItem $from $to }
        } e]} {
            lappend errors "$name: $e"
        } else {
            dict unset P($src,marked) $name
        }
    }
    . configure -cursor ""
    if {$useProg} progressClose
    refreshBoth
    if {[llength $errors]} { showErrors $errors }
}

proc fm::actCopy {} { transfer copy }
proc fm::actMove {} { transfer move }

proc fm::actDelete {} {
    variable active
    variable P
    variable cancelFlag
    set names [opSources $active]
    if {![llength $names]} return
    set n [llength $names]
    set lst [join [lrange $names 0 9] "\n"]
    if {$n > 10} { append lst "\n... and [expr {$n - 10}] more" }
    set r [tk_messageBox -type yesno -icon warning -default no -title Delete \
        -message "Delete $n item(s)?\n\n$lst"]
    if {$r ne "yes"} return
    set errors {}
    set i 0
    set useProg [expr {$n > 1}]
    if {$useProg} { progressOpen "Delete" $n }
    . configure -cursor watch
    update idletasks
    foreach name $names {
        if {$useProg} {
            progressStep "Delete: $name" $i
            if {$cancelFlag} break
        }
        incr i
        if {[catch {file delete -force -- [file join $P($active,path) $name]} e]} {
            lappend errors "$name: $e"
        } else {
            dict unset P($active,marked) $name
        }
    }
    . configure -cursor ""
    if {$useProg} progressClose
    refreshBoth
    if {[llength $errors]} { showErrors $errors }
}

proc fm::actMkdir {} {
    variable active
    variable P
    set name [prompt "Create directory" "New directory name:" ""]
    if {$name eq ""} return
    set path [absPath $P($active,path) $name]
    if {[pathExists $path]} {
        err "Already exists:\n$path"
        return
    }
    if {[catch {file mkdir $path} e]} { err $e; return }
    set parts [file split $name]
    while {[llength $parts] > 1 && [lindex $parts 0] eq "."} {
        set parts [lrange $parts 1 end]
    }
    set first [lindex $parts 0]
    refreshBoth
    refresh $active $first
}

proc fm::actNewFile {} {
    variable active
    variable P
    set name [prompt "Edit new file" "File name:" ""]
    if {$name eq ""} return
    set path [absPath $P($active,path) $name]
    if {[file isdirectory $path]} {
        err "Cannot edit a directory:\n$path"
        return
    }
    if {![pathExists $path]} {
        if {[catch {close [open $path w]} e]} { err $e; return }
    }
    set parts [file split $name]
    while {[llength $parts] > 1 && [lindex $parts 0] eq "."} {
        set parts [lrange $parts 1 end]
    }
    refreshBoth
    refresh $active [lindex $parts 0]
    editFile $path
}

proc fm::actRename {} {
    variable active
    variable P
    set cur [curEntry]
    if {![llength $cur]} return
    set old [lindex $cur 0]
    if {$old eq ".."} return
    set new [prompt "Rename" "Rename \"$old\" to:" $old]
    if {$new eq "" || $new eq $old} return
    set from [file join $P($active,path) $old]
    set to   [absPath $P($active,path) $new]
    set nfrom [file normalize $from]
    set nto [file normalize $to]
    if {$nfrom eq $nto} return
    if {[isRealDir $from] && [isSubpath $nfrom $nto]} {
        err "Cannot rename a directory into itself:\n$to"
        return
    }
    set sameInode 0
    if {[string equal -nocase $nfrom $nto] &&
        ![catch {file lstat $from s1}] && ![catch {file lstat $to s2}] &&
        $s1(dev) == $s2(dev) && $s1(ino) == $s2(ino)} {
        set sameInode 1
    }
    if {!$sameInode && [pathExists $to]} {
        if {[isRealDir $to]} {
            err "Cannot overwrite directory:\n$to"
            return
        }
        set r [tk_messageBox -type yesno -icon warning -default no \
            -message "\"$to\" already exists. Overwrite?"]
        if {$r ne "yes"} return
    }
    if {[catch {
        if {$sameInode} {
            file rename -force -- $from $to
        } else {
            moveItem $from $to
        }
    } e]} {
        err $e
        return
    }
    refreshBoth
    refresh $active [file tail $to]
}

proc fm::actView {} {
    variable active
    variable P
    set cur [curEntry]
    if {![llength $cur]} return
    lassign $cur name isdir
    if {$name eq ".."} return
    if {$isdir} {
        calcDirSize $active $name 1
        updateStatus $active
        return
    }
    viewFile [file join $P($active,path) $name]
}

proc fm::actEdit {} {
    variable active
    variable P
    set cur [curEntry]
    if {![llength $cur]} return
    lassign $cur name isdir
    if {$name eq ".." || $isdir} return
    editFile [file join $P($active,path) $name]
}

proc fm::actInfo {} {
    variable active
    variable P
    set names [opSources $active]
    if {![llength $names]} return
    . configure -cursor watch
    update idletasks
    set nf 0; set nd 0; set bytes 0
    foreach n $names {
        lassign [treeSize [file join $P($active,path) $n]] f d b
        incr nf $f; incr nd $d; incr bytes $b
    }
    . configure -cursor ""
    if {[llength $names] == 1} {
        set n [lindex $names 0]
        set path [file join $P($active,path) $n]
        set msg "Name: $n\nLocation: $P($active,path)\n"
        if {![catch {file lstat $path st}]} {
            append msg "Type: $st(type)\n"
            if {$st(type) eq "link"} {
                catch {append msg "Points to: [file readlink $path]\n"}
            }
            append msg [format "Permissions: %s (%04o)\n" \
                [permString $st(mode) [expr {$st(type) eq "directory"}] \
                    [expr {$st(type) eq "link"}]] [expr {$st(mode) & 4095}]]
            append msg "Modified: [clock format $st(mtime) -format {%Y-%m-%d %H:%M:%S}]\n"
        }
        if {[isRealDir $path]} {
            append msg "\nContains: $nf file(s), [expr {max(0, $nd - 1)}] sub-directories\n"
        }
        append msg "Total size: [fmtSize $bytes] ($bytes bytes)"
    } else {
        set msg "[llength $names] selected items\n\nFiles: $nf\nDirectories: $nd\nTotal size: [fmtSize $bytes] ($bytes bytes)"
    }
    tk_messageBox -icon info -title Properties -message $msg
}

# ---------------------------------------------------------------------------
#  Command line
# ---------------------------------------------------------------------------

proc fm::insertName {} {
    set cur [curEntry]
    if {![llength $cur]} return
    set n [lindex $cur 0]
    if {$n eq ".."} return
    .cmd.e insert end "[shellQuote $n] "
}

proc fm::focusCmd {} {
    focus .cmd.e
}

proc fm::histMove {d} {
    variable cmdHistory
    variable histPos
    set n [llength $cmdHistory]
    if {$n == 0} return
    set histPos [expr {max(0, min($n, $histPos + $d))}]
    .cmd.e delete 0 end
    if {$histPos < $n} { .cmd.e insert 0 [lindex $cmdHistory $histPos] }
}

proc fm::cmdRead {fd t} {
    if {![winfo exists $t]} {
        catch {fileevent $fd readable {}}
        catch {close $fd}
        return
    }
    if {[catch {read $fd} data]} { set data "" }
    if {$data ne ""} { textAppend $t [string map {\r\n \n} $data] }
    if {[eof $fd]} {
        catch {fileevent $fd readable {}}
        fconfigure $fd -blocking 1
        if {[catch {close $fd} e]} {
            textAppend $t "\n[string trim $e]\n"
        }
        textAppend $t "\n[done]\n"
        refreshBoth
    }
}

# Parse a standalone built-in "cd" command. Returns {1 target} if $cmd is a
# simple cd command (not chained with shell operators), or {0 ""} otherwise.
proc fm::parseCdCommand {cmd} {
    set cmd [string trim $cmd]
    if {![regexp {^cd(?:\s+(.*))?$} $cmd -> arg]} {
        return [list 0 ""]
    }
    set arg [string trim $arg]
    if {$arg eq ""} { return [list 1 ~] }
    if {[regexp {^'(.*)'$} $arg -> inner] &&
        [string first ' [string map [list {'\''} ""] $inner]] < 0} {
        return [list 1 [string map [list {'\''} '] $inner]]
    }
    if {[regexp {^"(.*)"$} $arg -> inner] &&
        [string first \" [string map [list {\"} ""] $inner]] < 0} {
        return [list 1 [string map [list {\"} \"] $inner]]
    }
    if {[regexp {[;&|]} $arg]} {
        return [list 0 ""]
    }
    return [list 1 $arg]
}

proc fm::runCommand {cmd} {
    variable active
    variable P
    set cmd [string trim $cmd]
    if {$cmd eq ""} return
    lassign [parseCdCommand $cmd] isCd arg
    if {$isCd} {
        if {$arg eq "-"} {
            if {[info exists P($active,prev)] && $P($active,prev) ne ""} {
                cd $active $P($active,prev)
            }
            return
        }
        cd $active [absPath $P($active,path) $arg]
        return
    }
    set old [pwd]
    if {[catch {::cd $P($active,path)} e]} {
        err "Cannot enter directory:\n$P($active,path)\n\n$e"
        return
    }
    set bg [regexp {^(.*[^&])\s*&\s*$} $cmd -> bgcmd]
    set runCmd [expr {$bg ? [string trim $bgcmd] : $cmd}]
    if {$::tcl_platform(platform) eq "windows"} {
        set argv [list cmd.exe /c $runCmd]
    } else {
        set argv [list sh -c $runCmd]
    }
    if {$bg} {
        # Detached background command, output discarded.
        set devnull [expr {$::tcl_platform(platform) eq "windows" ? "NUL:" : "/dev/null"}]
        set rc [catch {exec {*}$argv >$devnull 2>$devnull &} e]
        catch {::cd $old}
        if {$rc} { err $e; return }
        after 800 fm::refreshBoth
        return
    }
    set rc [catch {open [list | {*}$argv 2>@1] r} fd]
    catch {::cd $old}
    if {$rc} { err $fd; return }
    set t [showText "\$ $cmd" ""]
    fconfigure $fd -blocking 0
    fileevent $fd readable [list fm::cmdRead $fd $t]
}

proc fm::done {} { return "\[done\]" }

proc fm::cmdRun {} {
    variable cmdHistory
    variable histPos
    set cmd [.cmd.e get]
    .cmd.e delete 0 end
    if {[string trim $cmd] ne ""} {
        if {![llength $cmdHistory] || [lindex $cmdHistory end] ne $cmd} {
            lappend cmdHistory $cmd
            if {[llength $cmdHistory] > 200} {
                set cmdHistory [lrange $cmdHistory end-199 end]
            }
        }
        set histPos [llength $cmdHistory]
    }
    focusPanel
    runCommand $cmd
}

# ---------------------------------------------------------------------------
#  Bookmarks & configuration
# ---------------------------------------------------------------------------

proc fm::addBookmark {} {
    variable bookmarks
    variable active
    variable P
    set p $P($active,path)
    if {$p ni $bookmarks} { lappend bookmarks $p }
}

proc fm::removeBookmark {p} {
    variable bookmarks
    set i [lsearch -exact $bookmarks $p]
    if {$i >= 0} { set bookmarks [lreplace $bookmarks $i $i] }
}

proc fm::buildBookmarkMenu {} {
    variable bookmarks
    set m .menubar.bm
    $m delete 0 end
    destroy $m.rm
    $m add command -label "Add current directory" -accelerator Ctrl+B \
        -command fm::addBookmark
    $m add separator
    $m add command -label "Home" -command fm::cdHome
    foreach v [file volumes] {
        $m add command -label $v -command [list fm::cdActive $v]
    }
    if {[llength $bookmarks]} {
        $m add separator
        foreach b $bookmarks {
            $m add command -label $b -command [list fm::cdActive $b]
        }
        $m add separator
        menu $m.rm -tearoff 0
        foreach b $bookmarks {
            $m.rm add command -label $b -command [list fm::removeBookmark $b]
        }
        $m add cascade -label "Remove bookmark" -menu $m.rm
    }
}

proc fm::popBookmarks {} {
    variable active
    set t .main.$active.tree
    tk_popup .menubar.bm [winfo rootx $t] [winfo rooty $t]
}

proc fm::loadConfig {} {
    variable cfgFile
    set d {}
    if {[file readable $cfgFile]} {
        set fd ""
        if {![catch {
            set fd [open $cfgFile r]
            fconfigure $fd -encoding utf-8
            set d [read $fd]
        }]} {
            if {[catch {dict size $d}]} { set d {} }
        }
        if {$fd ne ""} { catch {close $fd} }
    }
    return $d
}

proc fm::saveConfig {} {
    variable P
    variable showHidden
    variable bookmarks
    variable cfgFile
    variable active
    set d [dict create \
        left $P(left,path) right $P(right,path) hidden $showHidden \
        bookmarks $bookmarks geometry [wm geometry .] active $active \
        sortl [list $P(left,sort) $P(left,rev)] \
        sortr [list $P(right,sort) $P(right,rev)]]
    catch {writeFile $cfgFile [encoding convertto utf-8 "$d\n"]}
}

proc fm::quit {} {
    variable E
    set editors {}
    foreach key [array names E *,path] {
        set w [string range $key 0 [expr {[string last , $key] - 1}]]
        if {$w ni $editors} { lappend editors $w }
    }
    foreach w $editors {
        if {[winfo exists $w]} {
            editClose $w
            # A remaining editor means the user cancelled or its save failed.
            if {[winfo exists $w]} { return }
        }
    }
    saveConfig
    exit
}

# ---------------------------------------------------------------------------
#  Help / About
# ---------------------------------------------------------------------------

proc fm::about {} {
    variable appName
    variable version
    tk_messageBox -title "About" -icon info -message \
        "$appName $version\n\nAn orthodox two-panel file manager written in Tcl/Tk.\nPress F1 for key bindings."
}

proc fm::help {} {
    showText "TKommander - key bindings" {
Navigation
  Tab / Left / Right      switch active panel
  Enter                   enter directory / open file with system handler
  Backspace, Alt+Up       parent directory
  Ctrl+\                  go to root          Ctrl+L / click path: type a path
  Alt+O                   show this directory in the other panel
  Ctrl+U                  swap panels
  Ctrl+R                  refresh             Ctrl+H: show/hide hidden files
  Ctrl+B / Ctrl+D         add bookmark / bookmark list
  <letters>               type-ahead search for file name
  Click column header     sort by that column (click again to reverse)

Selection (marking)
  Insert                  mark/unmark file and move down
  Space                   mark/unmark; on directories also computes size
  +  /  -                 select / unselect group by mask (e.g. *.txt;*.log)
  *                       invert marks (files)
  Ctrl+A                  mark all            Esc: clear all marks

File operations (work on marked items, or on the item under the cursor)
  F2 / Shift+F6           rename
  F3                      view (text/hex, Find: Ctrl+F, n/N); on dir: size
  F4                      edit (Find: Ctrl+F, F3/Shift+F3); Shift+F4: new file
  F5                      copy to other panel (or to another/new name)
  F6                      move to other panel
  F7                      make directory
  F8 / Delete             delete
  F9                      properties (recursive size etc.)
  F10 / Ctrl+Q            quit

Command line (bottom)
  Ctrl+E                  focus command line; Enter runs it in the active panel's
                          directory; 'cd <dir>' and 'cd -' work; '&' detaches.
  Ctrl+Enter              insert file name under cursor into the command line
  Up/Down                 command history; Esc / Tab: back to panel
}
}

# ---------------------------------------------------------------------------
#  Context menu
# ---------------------------------------------------------------------------

proc fm::contextMenu {side x y X Y} {
    set t .main.$side.tree
    set id [$t identify row $x $y]
    if {$id ne ""} {
        $t selection set $id
        $t focus $id
    }
    goPanel $side
    destroy .ctx
    menu .ctx -tearoff 0
    .ctx add command -label "Open"   -command fm::enter
    .ctx add command -label "View    F3" -command fm::actView
    .ctx add command -label "Edit    F4" -command fm::actEdit
    .ctx add separator
    .ctx add command -label "Copy    F5" -command fm::actCopy
    .ctx add command -label "Move    F6" -command fm::actMove
    .ctx add command -label "Rename  F2" -command fm::actRename
    .ctx add command -label "Delete  F8" -command fm::actDelete
    .ctx add separator
    .ctx add command -label "New directory" -command fm::actMkdir
    .ctx add command -label "Properties" -command fm::actInfo
    tk_popup .ctx $X $Y
}

# ---------------------------------------------------------------------------
#  User interface construction
# ---------------------------------------------------------------------------

proc fm::buildMenu {} {
    menu .menubar
    . configure -menu .menubar

    menu .menubar.file -tearoff 0
    .menubar add cascade -label Files -menu .menubar.file -underline 0
    .menubar.file add command -label "View"          -accelerator F3       -command fm::actView
    .menubar.file add command -label "Edit"          -accelerator F4       -command fm::actEdit
    .menubar.file add command -label "Edit new file" -accelerator Shift+F4 -command fm::actNewFile
    .menubar.file add separator
    .menubar.file add command -label "Copy"          -accelerator F5       -command fm::actCopy
    .menubar.file add command -label "Move"          -accelerator F6       -command fm::actMove
    .menubar.file add command -label "Rename"        -accelerator F2       -command fm::actRename
    .menubar.file add command -label "Make directory" -accelerator F7      -command fm::actMkdir
    .menubar.file add command -label "Delete"        -accelerator F8       -command fm::actDelete
    .menubar.file add separator
    .menubar.file add command -label "Properties"    -accelerator F9       -command fm::actInfo
    .menubar.file add separator
    .menubar.file add command -label "Quit"          -accelerator F10      -command fm::quit

    menu .menubar.mark -tearoff 0
    .menubar add cascade -label Mark -menu .menubar.mark -underline 0
    .menubar.mark add command -label "Select group..."   -accelerator +      -command {fm::selectGroup 1}
    .menubar.mark add command -label "Unselect group..." -accelerator -      -command {fm::selectGroup 0}
    .menubar.mark add command -label "Invert marks"      -accelerator *      -command fm::invertMarks
    .menubar.mark add command -label "Mark all"          -accelerator Ctrl+A -command fm::markAll
    .menubar.mark add command -label "Unmark all"        -accelerator Esc    -command fm::unmarkAll

    menu .menubar.cmd -tearoff 0
    .menubar add cascade -label Commands -menu .menubar.cmd -underline 0
    .menubar.cmd add command -label "Refresh"           -accelerator Ctrl+R -command fm::refreshBoth
    .menubar.cmd add checkbutton -label "Show hidden files" -accelerator Ctrl+H \
        -variable fm::showHidden -command fm::refreshBoth
    .menubar.cmd add command -label "Swap panels"       -accelerator Ctrl+U -command fm::swapPanels
    .menubar.cmd add command -label "Other panel = this directory" -accelerator Alt+O -command fm::mirror
    .menubar.cmd add separator
    .menubar.cmd add command -label "Parent directory"  -accelerator Backspace -command fm::up
    .menubar.cmd add command -label "Go to directory..." -accelerator Ctrl+L   -command fm::gotoPrompt
    .menubar.cmd add command -label "Home directory"    -command fm::cdHome
    .menubar.cmd add command -label "Root directory"    -accelerator "Ctrl+\\" -command fm::cdRoot
    .menubar.cmd add separator
    .menubar.cmd add command -label "Command line"      -accelerator Ctrl+E -command fm::focusCmd

    menu .menubar.sort -tearoff 0 -postcommand fm::syncSortMenu
    .menubar add cascade -label Sort -menu .menubar.sort -underline 0
    .menubar.sort add radiobutton -label "By name"      -variable fm::menuSort -value name -command {fm::setSort name}
    .menubar.sort add radiobutton -label "By extension" -variable fm::menuSort -value ext  -command {fm::setSort ext}
    .menubar.sort add radiobutton -label "By size"      -variable fm::menuSort -value size -command {fm::setSort size}
    .menubar.sort add radiobutton -label "By date"      -variable fm::menuSort -value date -command {fm::setSort date}
    .menubar.sort add separator
    .menubar.sort add checkbutton -label "Reverse order" -variable fm::menuRev -command fm::toggleReverse

    menu .menubar.bm -tearoff 0 -postcommand fm::buildBookmarkMenu
    .menubar add cascade -label Bookmarks -menu .menubar.bm -underline 0

    menu .menubar.help -tearoff 0
    .menubar add cascade -label Help -menu .menubar.help -underline 0
    .menubar.help add command -label "Key bindings" -accelerator F1 -command fm::help
    .menubar.help add command -label "About"        -command fm::about
}

proc fm::buildPanel {side col} {
    variable P
    variable ibg
    variable ifg
    set f .main.$side
    ttk::frame $f
    grid $f -row 0 -column $col -sticky nsew -padx 2 -pady 2

    label $f.path -textvariable [namespace current]::P($side,path) -anchor w \
        -width 1 -padx 4 -pady 2 -cursor hand2
    ttk::treeview $f.tree -columns {size date attr} -selectmode browse \
        -yscrollcommand [list $f.sb set]
    ttk::scrollbar $f.sb -orient vertical -command [list $f.tree yview]
    label $f.status -anchor w -width 1 -padx 4 -pady 2 -relief sunken -bd 1

    grid $f.path   -row 0 -column 0 -columnspan 2 -sticky ew
    grid $f.tree   -row 1 -column 0 -sticky nsew
    grid $f.sb     -row 1 -column 1 -sticky ns
    grid $f.status -row 2 -column 0 -columnspan 2 -sticky ew
    grid rowconfigure $f 1 -weight 1
    grid columnconfigure $f 0 -weight 1

    set ibg [$f.path cget -background]
    set ifg [$f.path cget -foreground]

    set P($side,path)   [file normalize ~]
    set P($side,prev)   ""
    set P($side,sort)   name
    set P($side,rev)    0
    set P($side,items)  [dict create]
    set P($side,byname) [dict create]
    set P($side,marked) [dict create]
    set P($side,dsize)  [dict create]

    set t $f.tree
    $t heading #0   -text Name -command [list fm::sortBy $side name]
    $t heading size -text Size -command [list fm::sortBy $side size]
    $t heading date -text Date -command [list fm::sortBy $side date]
    $t heading attr -text Attr
    $t column #0   -width 240 -stretch 1
    $t column size -width 80  -anchor e -stretch 0
    $t column date -width 120 -anchor w -stretch 0
    $t column attr -width 85  -anchor w -stretch 0

    $t tag configure dir    -foreground #1a4fa0 -font fmBold
    $t tag configure link   -foreground #118888
    $t tag configure hidden -foreground #888888
    $t tag configure marked -foreground #d01010 -font fmBold

    bind $f.path <Button-1> [list fm::gotoPrompt $side]
    bind $t <FocusIn>   [list fm::setActive $side]
    bind $t <Button-1>  "+fm::setActive $side"
    bind $t <Double-Button-1> [list fm::onDouble $side %W %x %y]
    bind $t <Button-3>  [list fm::contextMenu $side %x %y %X %Y]
    if {[tk windowingsystem] eq "aqua"} {
        bind $t <Button-2>         [list fm::contextMenu $side %x %y %X %Y]
        bind $t <Control-Button-1> [list fm::contextMenu $side %x %y %X %Y]
    }
    bind $t <KeyPress>  [list fm::typeAhead $side %A %s]

    set bindings {
        <Return>            fm::enter
        <KP_Enter>          fm::enter
        <BackSpace>         fm::up
        <Alt-Up>            fm::up
        <Tab>               fm::switchPanel
        <ISO_Left_Tab>      fm::switchPanel
        <Insert>            fm::markCurrent
        <space>             {fm::markCurrent 1}
        <Delete>            fm::actDelete
        <plus>              {fm::selectGroup 1}
        <KP_Add>            {fm::selectGroup 1}
        <minus>             {fm::selectGroup 0}
        <KP_Subtract>       {fm::selectGroup 0}
        <asterisk>          fm::invertMarks
        <KP_Multiply>       fm::invertMarks
        <Control-a>         fm::markAll
        <Control-A>         fm::markAll
        <Escape>            fm::unmarkAll
        <Control-r>         fm::refreshBoth
        <Control-R>         fm::refreshBoth
        <Control-h>         fm::toggleHidden
        <Control-H>         fm::toggleHidden
        <Control-u>         fm::swapPanels
        <Control-U>         fm::swapPanels
        <Control-b>         fm::addBookmark
        <Control-B>         fm::addBookmark
        <Control-d>         fm::popBookmarks
        <Control-D>         fm::popBookmarks
        <Alt-o>             fm::mirror
        <Alt-O>             fm::mirror
        <Control-l>         fm::gotoPrompt
        <Control-L>         fm::gotoPrompt
        <Control-e>         fm::focusCmd
        <Control-E>         fm::focusCmd
        <Control-Return>    fm::insertName
        <Control-KP_Enter>  fm::insertName
        <Control-backslash> fm::cdRoot
        <Left>              {fm::goPanel left}
        <Right>             {fm::goPanel right}
    }
    foreach {seq script} $bindings {
        bind $t $seq "$script; break"
    }
}

proc fm::buildUI {} {
    variable appName
    wm title . $appName
    wm minsize . 700 380
    wm protocol . WM_DELETE_WINDOW fm::quit

    if {[tk windowingsystem] eq "x11"} { catch {ttk::style theme use clam} }
    set f [font actual TkDefaultFont]
    dict set f -weight bold
    catch {font create fmBold {*}$f}
    ttk::style configure Treeview -rowheight [expr {[font metrics TkDefaultFont -linespace] + 4}]
    # Work around Tk 8.6.9 bug where tag colours are ignored.
    foreach opt {-foreground -background} {
        set out {}
        catch {
            foreach {spec val} [ttk::style map Treeview $opt] {
                if {$spec ne "!disabled !selected"} { lappend out $spec $val }
            }
            ttk::style map Treeview $opt $out
        }
    }

    buildMenu

    ttk::frame .keys
    set i 0
    foreach {key label cmd} {
        F1 Help fm::help   F2 Rename fm::actRename   F3 View fm::actView
        F4 Edit fm::actEdit   F5 Copy fm::actCopy   F6 Move fm::actMove
        F7 MkDir fm::actMkdir   F8 Delete fm::actDelete   F9 Info fm::actInfo
        F10 Quit fm::quit
    } {
        ttk::button .keys.b$i -text "$key $label" -command $cmd -takefocus 0
        grid .keys.b$i -row 0 -column $i -sticky ew
        grid columnconfigure .keys $i -weight 1 -uniform keys
        incr i
    }

    ttk::frame .cmd
    ttk::label .cmd.p -textvariable fm::cmdPrompt
    ttk::entry .cmd.e
    pack .cmd.p -side left -padx 2
    pack .cmd.e -side left -fill x -expand 1 -padx 2 -pady 2
    bind .cmd.e <Return>   fm::cmdRun
    bind .cmd.e <KP_Enter> fm::cmdRun
    bind .cmd.e <Escape>   {.cmd.e delete 0 end; fm::focusPanel}
    bind .cmd.e <Tab>      {fm::focusPanel; break}
    bind .cmd.e <Up>       {fm::histMove -1; break}
    bind .cmd.e <Down>     {fm::histMove 1; break}

    ttk::frame .main
    grid columnconfigure .main {0 1} -weight 1 -uniform panels
    grid rowconfigure .main 0 -weight 1
    buildPanel left 0
    buildPanel right 1

    pack .keys -side bottom -fill x
    pack .cmd  -side bottom -fill x
    pack .main -side top -fill both -expand 1

    # Function keys (global)
    bind . <F1>        fm::help
    bind . <F2>        fm::actRename
    bind . <F3>        fm::actView
    bind . <F4>        fm::actEdit
    bind . <Shift-F4>  fm::actNewFile
    bind . <F5>        fm::actCopy
    bind . <F6>        fm::actMove
    bind . <Shift-F6>  fm::actRename
    bind . <F7>        fm::actMkdir
    bind . <F8>        fm::actDelete
    bind . <F9>        fm::actInfo
    bind . <F10>       fm::quit
    bind . <Control-q> fm::quit
    bind . <Control-Q> fm::quit
}

proc fm::main {} {
    variable P
    variable showHidden
    variable bookmarks
    variable active

    set cfg [loadConfig]
    if {[dict exists $cfg hidden] && [dict get $cfg hidden] in {0 1}} {
        set showHidden [dict get $cfg hidden]
    }
    if {[dict exists $cfg bookmarks]} {
        set bms [dict get $cfg bookmarks]
        if {![catch {llength $bms}]} { set bookmarks $bms }
    }

    buildUI
    wm geometry . 1100x650
    if {[dict exists $cfg geometry]} { catch {wm geometry . [dict get $cfg geometry]} }
    foreach {side key} {left sortl right sortr} {
        if {[dict exists $cfg $key]} {
            lassign [dict get $cfg $key] s r
            if {$s in {name ext size date} && $r in {0 1}} {
                set P($side,sort) $s
                set P($side,rev) $r
            }
        }
    }

    set home [file normalize ~]
    set dirs [list $home $home]
    if {[dict exists $cfg left]}  { lset dirs 0 [dict get $cfg left] }
    if {[dict exists $cfg right]} { lset dirs 1 [dict get $cfg right] }
    for {set i 0} {$i < 2 && $i < [llength $::argv]} {incr i} {
        set a [lindex $::argv $i]
        if {![catch {file normalize $a} norm] && [file isdirectory $norm]} {
            lset dirs $i $norm
        }
    }
    foreach side {left right} d $dirs {
        if {[catch {file normalize $d} d]} { set d $home }
        while {![file isdirectory $d] && [file dirname $d] ne $d} { set d [file dirname $d] }
        if {![file isdirectory $d]} { set d $home }
        set P($side,path) $d
        refresh $side
    }
    set start left
    if {[dict exists $cfg active] && [dict get $cfg active] in {left right}} {
        set start [dict get $cfg active]
    }
    goPanel $start
}

if {![info exists ::fm::noMain]} {
    fm::main
}
