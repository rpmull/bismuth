// UdpSocket.tryRecvInto / trySendTo: polling without waiting
import std.net;

fn main() : void ! net.NetError {
    let a = net.udpBind("127.0.0.1:0")?;
    let b = net.udpBind("127.0.0.1:0")?;
    var buf = List<u8>();
    let none = a.tryRecvInto(ref buf)?;
    print("nothing waiting: {none == null}");
    let to = net.resolveAddr("127.0.0.1:{a.port()}")?;
    let List<u8> msg = [1, 2, 3];
    let sent = unsafe { b.trySendTo(msg.asSlice().data(), 3, to)? };
    print("sent: {sent}");
    var got = false;
    for i in 0..200 {
        let from = a.tryRecvInto(ref buf)?;
        if from != null {
            print("received {buf} from b: {from.port() == b.port()}");
            got = true;
            break;
        }
        sleep(1.ms);
    }
    print("got: {got}");
    let again = a.tryRecvInto(ref buf)?;
    print("then nothing: {again == null}");
    a.close();
    print("closed: {a.tryRecvInto(ref buf).isErr()}");
}
