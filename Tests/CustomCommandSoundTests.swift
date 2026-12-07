// Production identity, private assignment store and signal checks; no sound plays. — GPT-6.1 Sol
import Foundation
import CryptoKit
import SQLite3
import AVFoundation
import Darwin
@main enum CustomCommandSoundTests {
    static func main() throws {
        var checks=0
        func check(_ value:Bool,_ name:String) { precondition(value,name);checks+=1 }
        let temporary=FileManager.default.temporaryDirectory.appendingPathComponent("HChatCustomSound-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:temporary,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        // SQLITE_OPEN_NOFOLLOW rejects /var: use its actual /private/var path.
        guard let resolved=realpath(temporary.path,nil) else { fatalError("No scratch path") }
        let root=URL(fileURLWithPath:String(cString:resolved));free(resolved)
        defer { try? FileManager.default.removeItem(at:root) }
        let url=root.appendingPathComponent("owned/defaults.sqlite3")
        func identity(_ name:String,_ argument:String="one")->CustomCommandSound.Identity {
            .init(name:name,executable:"/bin/echo",arguments:[argument],workingDirectory:"")
        }
        let store=CustomCommandSound.Store(url:url)
        let first=try store.recipe(for:identity("First"))
        check(try store.recipe(for:identity("First"))==first,"An existing command reads the same recipe")
        let second=try store.recipe(for:identity("Second"))
        check(second != first,"Independent names get different defaults")
        check(try store.recipe(for:identity("First","different")) != first,"Same label with different action definitions cannot collide")
        check(try CustomCommandSound.Store(url:url).recipe(for:identity("First"))==first,"Assignment survives a new owner")
        let original=CustomScriptPhrases.Command(name:"Owned",phrases:["Alpha"],executable:"/bin/echo",arguments:nil,workingDirectory:nil)
        let alias=CustomScriptPhrases.Command(name:"Owned",phrases:["Beta","Other beta"],executable:"/bin/echo",arguments:[],workingDirectory:nil)
        check(original.soundIdentity==alias.soundIdentity,"Aliases and empty-argument formatting do not alter identity")
        let originalControl = try original.soundIdentity.preferenceControl()
        check(try alias.soundIdentity.preferenceControl() == originalControl, "Aliases share the identity-specific sound preference")
        check(originalControl.hasPrefix("customScriptIdentity.v1.") && !originalControl.hasPrefix("customScript."), "Identity keys cannot collide with any legacy command name")
        check(original.soundIdentity.control == "customScript.Owned", "Receipt and legacy preference controls keep their original spelling")
        let changedIdentities = [
            CustomCommandSound.Identity(name: "Renamed", executable: "/bin/echo", arguments: [], workingDirectory: ""),
            CustomCommandSound.Identity(name: "Owned", executable: "/bin/other", arguments: [], workingDirectory: ""),
            CustomCommandSound.Identity(name: "Owned", executable: "/bin/echo", arguments: ["one"], workingDirectory: ""),
            CustomCommandSound.Identity(name: "Owned", executable: "/bin/echo", arguments: [], workingDirectory: "/fixture")
        ]
        var changedControls = Set<String>()
        for changed in changedIdentities {
            let control = try changed.preferenceControl()
            check(control != originalControl && changedControls.insert(control).inserted, "Each saved definition owns an independent override address")
            check(try changed.preferenceControl() == control, "Identity preference addresses are stable without an assignment-store write")
        }
        let definitions=try JSONEncoder().encode([original])
        check(try CustomScriptPhrases(data:definitions).entries==[original],"Existing script schema remains accepted without new fields")
        var seeds=Set<UInt32>(),shapes=Set<[UInt8]>()
        for index in 0..<1000 {
            let seed=try store.recipe(for:identity("Command\(index)"))
            check(seeds.insert(seed).inserted,"Store allocation is collision-free")
            check(shapes.insert(CustomCommandSound.notes(for:seed)).inserted,"Recipe permutation retains distinct note shapes")
        }
        check(try store.recipe(for:identity("First"))==first,"Adding commands never reassigns an old cue")
        let mode=(try FileManager.default.attributesOfItem(atPath:url.path)[.posixPermissions] as! NSNumber).intValue
        check(mode & 0o077 == 0,"Assignment file remains private")
        var hashes=Set<Data>()
        for seed in 1...40 {
            let data=CustomCommandSound.wave(recipe:UInt32(seed),level:0.1)
            let player=try AVAudioPlayer(data:data)
            check(player.duration>0.2 && player.duration<0.5,"Native AVAudioPlayer decodes the generated cue without playback")
            check(data.count>10_000 && data.count<45_000,"Cue output has a fixed short memory bound")
            check(String(decoding:data.prefix(4),as:UTF8.self)=="RIFF" && String(decoding:data[8..<12],as:UTF8.self)=="WAVE","Native WAV envelope")
            check(hashes.insert(Data(SHA256.hash(data:data))).inserted,"Distinct defaults have different waveforms")
            let level=CustomCommandSound.referenceLevel(data)
            check(level>0.05 && level<0.15,"Non-silent bounded cue level")
            check(CustomCommandSound.wave(recipe:UInt32(seed),level:0.1)==data,"Same recipe is reproducible")
        }
        let unsafe=root.appendingPathComponent("unsafe.sqlite3")
        FileManager.default.createFile(atPath:unsafe.path,contents:Data(),attributes:[.posixPermissions:0o644])
        do { _=try CustomCommandSound.Store(url:unsafe).recipe(for:identity("Unsafe"));preconditionFailure() }
        catch { check((try Data(contentsOf:unsafe)).isEmpty,"Unsafe files are refused without rewrite") }
        let symlink=root.appendingPathComponent("link.sqlite3")
        try FileManager.default.createSymbolicLink(at:symlink,withDestinationURL:url)
        do { _=try CustomCommandSound.Store(url:symlink).recipe(for:identity("Link"));preconditionFailure() }
        catch { check(try store.recipe(for:identity("First"))==first,"Symlink refusal preserves actual owner") }
        let unknown=root.appendingPathComponent("unknown.sqlite3")
        var database:OpaquePointer?
        precondition(sqlite3_open(unknown.path,&database)==SQLITE_OK)
        precondition(sqlite3_exec(database,"PRAGMA user_version=99",nil,nil,nil)==SQLITE_OK)
        sqlite3_close(database);try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:unknown.path)
        let before=try Data(contentsOf:unknown)
        do { _=try CustomCommandSound.Store(url:unknown).recipe(for:identity("Unknown"));preconditionFailure() }
        catch { check(try Data(contentsOf:unknown)==before,"Unknown versions are not overwritten") }
        print("Custom command sound identity/store/wave: \(checks) checks passed; no playback or script launch.")
    }
}
