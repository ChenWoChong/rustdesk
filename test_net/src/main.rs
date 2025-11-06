use default_net::Interface;

fn main() {
    let interfaces = default_net::get_interfaces();
    println!("Found {} interfaces:", interfaces.len());
    println!();
    
    for (i, interface) in interfaces.iter().enumerate() {
        println!("Interface #{}", i + 1);
        println!("  Name: {:?}", interface.name);
        println!("  Description: {:?}", interface.description);
        println!("  MAC Address: {:?}", interface.mac_addr);
        println!("  IPv4 Addresses: {:?}", interface.ipv4);
        println!("  IPv6 Addresses: {:?}", interface.ipv6);
        println!("  Is Up: {:?}", interface.is_up);
        println!("  Is Loopback: {:?}", interface.is_loopback);
        println!("  Is Multicast: {:?}", interface.is_multicast);
        println!("  Is Broadcast: {:?}", interface.is_broadcast);
        println!("  Is Point to Point: {:?}", interface.is_point_to_point);
        println!("  MTU: {:?}", interface.mtu);
        println!();
    }
}