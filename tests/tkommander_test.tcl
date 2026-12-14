package require tcltest
namespace import ::tcltest::*

namespace eval fm { variable noMain 1 }
source [file join [file dirname [file dirname [info script]]] tkommander.tcl]

proc tempRoot {} {
    set root [file join [tcltest::temporaryDirectory] "tkm-[pid]-[clock seconds]-[clock clicks]"]
    file mkdir $root
    return $root
}

proc cleanupRoot {root} {
    if {[file isdirectory $root]} {
        file delete -force -- $root
    }
}

test copy-file-to-directory "Copy a regular file into a directory" -body {
    set root [tempRoot]
    set src [file join $root source.txt]
    set dst [file join $root target]
    set fd [open $src w]
    puts -nonewline $fd "hello"
    close $fd
    file mkdir $dst
    fm::copyItem $src $dst
    set fd [open [file join $dst source.txt] r]
    set data [read $fd]
    close $fd
    cleanupRoot $root
    set data
} -result hello

test copy-directory-merges "Merge source directory contents into destination" -body {
    set root [tempRoot]
    set src [file join $root src]
    set dst [file join $root dst]
    file mkdir $src
    file mkdir $dst
    set fd [open [file join $src one.txt] w]
    puts -nonewline $fd "one"
    close $fd
    set fd [open [file join $dst two.txt] w]
    puts -nonewline $fd "two"
    close $fd
    fm::copyItem $src $dst
    set ok [expr {[file exists [file join $dst one.txt]] &&
                  [file exists [file join $dst two.txt]]}]
    cleanupRoot $root
    set ok
} -result 1

test copy-symbolic-link "Preserve a symbolic link while copying" -body {
    set root [tempRoot]
    set target [file join $root target.txt]
    set link [file join $root source.link]
    set fd [open $target w]
    close $fd
    if {[catch {file link -symbolic $link $target}]} {
        cleanupRoot $root
        return 0
    }
    fm::copyItem $link [file join $root copied.link]
    set ok [expr {[file type [file join $root copied.link]] eq "link"}]
    cleanupRoot $root
    set ok
} -result 1

test write-file-keeps-directory "Write file contents atomically" -body {
    set root [tempRoot]
    set path [file join $root data.txt]
    fm::writeFile $path "new data"
    set fd [open $path r]
    set data [read $fd]
    close $fd
    cleanupRoot $root
    set data
} -result {new data}

test tree-size-counts-content "Count files, directories, and bytes recursively" -body {
    set root [tempRoot]
    set fd [open [file join $root a.txt] w]
    puts -nonewline $fd "abc"
    close $fd
    lassign [fm::treeSize $root] files dirs bytes
    cleanupRoot $root
    expr {$files == 1 && $dirs == 1 && $bytes == 3}
} -result 1

test abs-path-invalid-tilde "Do not throw on nonexistent ~user" -body {
    set base [tempRoot]
    set res [fm::absPath $base "~nonexistent_tkm_user_99999"]
    set expected "[file normalize $base]/~nonexistent_tkm_user_99999"
    cleanupRoot $base
    expr {$res eq $expected}
} -result 1

test perm-string-special-bits "Format setuid, setgid, and sticky bits" -body {
    list \
        [fm::permString 04755 0 0] \
        [fm::permString 04644 0 0] \
        [fm::permString 02750 1 0] \
        [fm::permString 02740 1 0] \
        [fm::permString 01777 1 0] \
        [fm::permString 01776 1 0] \
        [fm::permString 0777 0 1]
} -result {-rwsr-xr-x -rwSr--r-- drwxr-s--- drwxr-S--- drwxrwxrwt drwxrwxrwT lrwxrwxrwx}

test file-ext-dotfiles "Handle dotfiles properly when computing extensions" -body {
    list \
        [fm::fileExt ".bashrc"] \
        [fm::fileExt ".foo.bak"] \
        [fm::fileExt "notes.txt"] \
        [fm::fileExt "README"]
} -result {{} .bak .txt {}}

test is-subpath-cases "Check ancestor/descendant path containment" -body {
    list \
        [fm::isSubpath /tmp/a /tmp/a] \
        [fm::isSubpath /tmp/a /tmp/a/b] \
        [fm::isSubpath /tmp/a /tmp/ab] \
        [fm::isSubpath / /tmp/a] \
        [fm::isSubpath /tmp/a /tmp]
} -result {1 1 0 1 0}

test hexdump-bytes "Format empty, printable, NUL, and high bytes accurately" -body {
    set empty [fm::hexdump ""]
    set sample [fm::hexdump [binary format c* {0 65 126 127 255}]]
    list $empty $sample
} -result {{} {00000000  00 41 7e 7f ff                                   .A~..}}

test parse-cd-command "Distinguish standalone cd from shell chains and unquote" -body {
    list \
        [fm::parseCdCommand "cd"] \
        [fm::parseCdCommand "cd -"] \
        [fm::parseCdCommand "cd /tmp"] \
        [fm::parseCdCommand "cd 'My Folder'"] \
        [fm::parseCdCommand "cd 'It'\\''s a dir'"] \
        [fm::parseCdCommand {cd "two words"}] \
        [fm::parseCdCommand "cd 'semi;dir'"] \
        [fm::parseCdCommand "cd sub && ls"] \
        [fm::parseCdCommand "cd /tmp; pwd"] \
        [fm::parseCdCommand "cd 'a' && echo 'b'"] \
        [fm::parseCdCommand "ls -la"]
} -result {{1 ~} {1 -} {1 /tmp} {1 {My Folder}} {1 {It's a dir}} {1 {two words}} {1 {semi;dir}} {0 {}} {0 {}} {0 {}} {0 {}}}

test copy-dir-into-self-fails "Reject copying a directory into itself" -body {
    set root [tempRoot]
    set src [file join $root dir]
    file mkdir $src
    set rc [catch {fm::copyItem $src [file join $src sub]} err]
    cleanupRoot $root
    list $rc [string match "*into itself*" $err]
} -result {1 1}

test copy-file-over-symlink-to-dir "Replace symlink-to-dir when copying file over it" -body {
    set root [tempRoot]
    set realdir [file join $root realdir]
    set targetFile [file join $realdir keep.txt]
    file mkdir $realdir
    set fd [open $targetFile w]; puts -nonewline $fd "keep"; close $fd
    set src [file join $root same]
    set fd [open $src w]; puts -nonewline $fd "new"; close $fd
    set dstParent [file join $root dst]
    file mkdir $dstParent
    set sym [file join $dstParent same]
    if {[catch {file link -symbolic $sym $realdir}]} {
        cleanupRoot $root
        return 1
    }
    fm::copyItem $src $sym
    set ok [expr {[file type $sym] eq "file" && [file exists $targetFile]}]
    cleanupRoot $root
    set ok
} -result 1

test copy-dir-over-symlink-to-dir "Replace symlink-to-dir without merging into target" -body {
    set root [tempRoot]
    set realdir [file join $root realdir]
    file mkdir $realdir
    set src [file join $root src]
    file mkdir $src
    set fd [open [file join $src from_src.txt] w]; close $fd
    set sym [file join $root sym]
    if {[catch {file link -symbolic $sym $realdir}]} {
        cleanupRoot $root
        return 1
    }
    fm::copyItem $src $sym
    set ok [expr {[file type $sym] eq "directory" &&
                  [file exists [file join $sym from_src.txt]] &&
                  ![file exists [file join $realdir from_src.txt]]}]
    cleanupRoot $root
    set ok
} -result 1

test move-file-over-same-named-dir-fails "Do not silently move file inside same-named directory" -body {
    set root [tempRoot]
    set src [file join $root foo]
    set dstParent [file join $root dst]
    set dstDir [file join $dstParent foo]
    file mkdir $dstDir
    set fd [open $src w]; puts -nonewline $fd "data"; close $fd
    set rc [catch {fm::moveItem $src $dstDir} err]
    set stillThere [file exists $src]
    set notInside [expr {![file exists [file join $dstDir foo]]}]
    cleanupRoot $root
    list $rc $stillThere $notInside [string match "*Cannot overwrite directory*" $err]
} -result {1 1 1 1}

test move-dir-merges "Move directory into existing directory merges contents" -body {
    set root [tempRoot]
    set src [file join $root src]
    set dst [file join $root dst]
    file mkdir $src $dst
    close [open [file join $src a.txt] w]
    close [open [file join $dst b.txt] w]
    fm::moveItem $src $dst
    set ok [expr {![file exists $src] &&
                  [file exists [file join $dst a.txt]] &&
                  [file exists [file join $dst b.txt]]}]
    cleanupRoot $root
    set ok
} -result 1

test write-file-missing-dir-error "Report actual OS error when parent directory does not exist" -body {
    set root [tempRoot]
    set bad [file join $root nonexistent_dir file.txt]
    set rc [catch {fm::writeFile $bad "hello"} err]
    cleanupRoot $root
    list $rc [expr {![string match "Cannot create a temporary file*" $err]}]
} -result {1 1}

test config-utf8-and-corrupt "Preserve UTF-8 paths in config and survive corrupt files" -body {
    set root [tempRoot]
    set oldCfg $fm::cfgFile
    set fm::cfgFile [file join $root test.conf]
    set udir [file join $root "caf\u00e9-\u4e2d\u6587"]
    fm::writeFile $fm::cfgFile [encoding convertto utf-8 "[dict create left $udir hidden 1]\n"]
    set loaded [fm::loadConfig]
    set ok1 [expr {[dict get $loaded left] eq $udir && [dict get $loaded hidden] == 1}]
    fm::writeFile $fm::cfgFile "not a \{valid dict"
    set ok2 [expr {[fm::loadConfig] eq {}}]
    set fm::cfgFile $oldCfg
    cleanupRoot $root
    list $ok1 $ok2
} -result {1 1}

if {![catch {package present Tk}]} {
    test gui-smoke-panels-viewer-editor "Smoke-test UI, typeAhead cycling, viewer, and editor cleanup" -body {
        set root [tempRoot]
        set d1 [file join $root left]
        set d2 [file join $root right]
        file mkdir $d1 $d2
        foreach f {alpha.txt apricot.txt avocado.txt} {
            set fd [open [file join $d1 $f] w]
            puts $fd "hello $f\nsecond line"
            close $fd
        }
        fm::buildUI
        fm::cd left $d1
        fm::cd right $d2
        fm::goPanel left
        update

        # Type-ahead cycling on repeated 'a'
        fm::typeAhead left a 0
        set first [lindex [fm::curEntry left] 0]
        fm::typeAhead left a 0
        set second [lindex [fm::curEntry left] 0]

        # Sort menu sync
        fm::setSort size
        fm::toggleReverse
        fm::syncSortMenu
        set sortOk [expr {$fm::menuSort eq "size" && $fm::menuRev == 1}]

        # Viewer open, find, and cleanup (ensure wrap($w) is freed)
        fm::viewFile [file join $d1 alpha.txt]
        set vw [lindex [winfo children .] end]
        $vw.bar.e insert 0 "second"
        fm::viewFind $vw forward
        set hitOk [expr {[llength [$vw.t tag ranges findhit]] == 2}]
        destroy $vw
        update
        set viewClean [expr {![info exists fm::wrap($vw)] && ![llength [array names fm::V $vw,*]]}]

        # Editor open, cursor update, and cleanup
        fm::editFile [file join $d1 alpha.txt]
        set ew [lindex [winfo children .] end]
        $ew.t mark set insert 2.3
        fm::editCursor $ew
        set posTxt [$ew.bar.pos cget -text]
        fm::editClose $ew
        update
        set editClean [expr {![info exists fm::wrap($ew)] && ![llength [array names fm::E $ew,*]]}]

        cleanupRoot $root
        list $first $second $sortOk $hitOk $viewClean $posTxt $editClean
    } -result {alpha.txt apricot.txt 1 1 1 {Ln 2, Col 4} 1}
}

cleanupTests
